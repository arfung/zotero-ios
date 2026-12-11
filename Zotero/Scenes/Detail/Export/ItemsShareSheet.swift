//
//  ItemsShareSheet.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import LinkPresentation
import UIKit

import CocoaLumberjackSwift
import RxSwift

/// The items list's Share: the system share sheet with the selected items' bibliography in the Quick Copy style, rendered only once an activity is chosen,
/// plus "Create Bibliography…", "Generate Report…" and "Export…" for the other formats.
enum ItemsShareSheet {
    static func present(
        from presenter: UIViewController,
        button: UIBarButtonItem?,
        itemIds: [String],
        libraryId: LibraryIdentifier,
        citationController: CitationController,
        createBibliography: @escaping () -> Void,
        generateReport: @escaping () -> Void,
        export: @escaping () -> Void
    ) {
        // Custom activities only record what to do: the sheet they open is presented once the share sheet is gone
        var pendingAction: (() -> Void)?
        let activities = [
            ItemsShareActivity(kind: .createBibliography) { pendingAction = createBibliography },
            ItemsShareActivity(kind: .generateReport) { pendingAction = generateReport },
            ItemsShareActivity(kind: .export) { pendingAction = export }
        ]
        let provider = BibliographyItemProvider(itemIds: itemIds, libraryId: libraryId, citationController: citationController)
        let controller = UIActivityViewController(activityItems: [provider], applicationActivities: activities)
        if let button {
            controller.popoverPresentationController?.sourceItem = button
        } else {
            controller.popoverPresentationController?.sourceView = presenter.view
            controller.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
            controller.popoverPresentationController?.permittedArrowDirections = []
        }
        controller.completionWithItemsHandler = { _, _, _, _ in
            guard let action = pendingAction else { return }
            pendingAction = nil
            action()
        }
        presenter.present(controller, animated: true)
    }
}

private final class ItemsShareActivity: UIActivity {
    static let typePrefix = "org.zotero.ios.share."

    private let kind: ItemAction.Kind
    private let action: () -> Void

    init(kind: ItemAction.Kind, action: @escaping () -> Void) {
        self.kind = kind
        self.action = action
        super.init()
    }

    override class var activityCategory: UIActivity.Category {
        return .action
    }

    override var activityType: UIActivity.ActivityType? {
        return UIActivity.ActivityType(Self.typePrefix + "\(kind)")
    }

    override var activityTitle: String? {
        return ItemAction(type: kind).title
    }

    override var activityImage: UIImage? {
        return ItemAction(type: kind).image
    }

    override func canPerform(withActivityItems activityItems: [Any]) -> Bool {
        return true
    }

    override func perform() {
        action()
        activityDidFinish(true)
    }
}

/// Renders the bibliography as plain text when the share sheet asks for it, on the provider's own thread, so the sheet opens at once.
private final class BibliographyItemProvider: UIActivityItemProvider, @unchecked Sendable {
    private static let timeout: DispatchTimeInterval = .seconds(30)

    private let itemIds: [String]
    private let libraryId: LibraryIdentifier
    private weak var citationController: CitationController?

    init(itemIds: [String], libraryId: LibraryIdentifier, citationController: CitationController) {
        self.itemIds = itemIds
        self.libraryId = libraryId
        self.citationController = citationController
        super.init(placeholderItem: "")
    }

    /// The share sheet's header, which would be blank for the empty placeholder.
    override func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = L10n.Citation.bibliography
        metadata.iconProvider = NSItemProvider(object: UIImage(systemName: "list.bullet.rectangle") ?? UIImage())
        return metadata
    }

    override var item: Any {
        // The custom activities don't use the bibliography
        if let activityType, activityType.rawValue.hasPrefix(ItemsShareActivity.typePrefix) {
            return ""
        }

        let semaphore = DispatchSemaphore(value: 0)
        var result = ""
        var disposable: Disposable?
        DispatchQueue.main.async { [weak self] in
            guard let self, let citationController else {
                semaphore.signal()
                return
            }
            disposable = citationController.startSession(for: itemIds, libraryId: libraryId, styleId: Defaults.shared.quickCopyStyleId, localeId: Defaults.shared.quickCopyLocaleId)
                .observe(on: MainScheduler.instance)
                .flatMap { [weak citationController] session -> Single<String> in
                    guard let citationController else { return .just("") }
                    return citationController.bibliography(for: session, format: .text)
                        .observe(on: MainScheduler.instance)
                        .do(onSuccess: { _ in
                            citationController.endSession(session)
                        }, onError: { _ in
                            citationController.endSession(session)
                        })
                }
                .subscribe(onSuccess: { text in
                    result = text
                    semaphore.signal()
                }, onFailure: { error in
                    DDLogError("ItemsShareSheet: can't create bibliography - \(error)")
                    semaphore.signal()
                })
        }
        if semaphore.wait(timeout: .now() + Self.timeout) == .timedOut {
            DDLogError("ItemsShareSheet: bibliography timed out")
            DispatchQueue.main.async {
                disposable?.dispose()
            }
        }
        return result
    }
}
