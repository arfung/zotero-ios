//
//  CitationBibliographyExportCoordinator.swift
//  Zotero
//
//  Created by Michal Rentka on 01.07.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import SwiftUI

import CocoaLumberjackSwift

protocol CitationBibliographyExportCoordinatorDelegate: AnyObject {
    func showStylePicker(picked: @escaping (Style) -> Void)
    func showLanguagePicker(picked: @escaping (ExportLocale) -> Void)
    func copied(mode: CitationBibliographyExportState.OutputMode)
    func share(output: CitationBibliographyExportState.Output, from button: UIBarButtonItem)
    func print(formatter: UIPrintFormatter, jobName: String, from button: UIBarButtonItem)
    func cancel()
}

final class CitationBibliographyExportCoordinator: NSObject, Coordinator {
    weak var parentCoordinator: Coordinator?
    var childCoordinators: [Coordinator]
    weak var navigationController: UINavigationController?

    private static let formSheetSize = CGSize(width: 620, height: 760)
    private let itemIds: [String]
    private let libraryId: LibraryIdentifier
    private let title: String?
    private unowned let controllers: Controllers
    private var viewModel: ViewModel<CitationBibliographyExportActionHandler>?

    /// Presents the bibliography sheet for `itemIds` from `presenter`, as a child of `parent`.
    static func present(
        from presenter: UIViewController,
        itemIds: [String],
        libraryId: LibraryIdentifier,
        title: String?,
        controllers: Controllers,
        parent: Coordinator
    ) {
        let navigationController = NavigationViewController()
        navigationController.modalPresentationStyle = .formSheet
        navigationController.preferredContentSize = formSheetSize
        // In a compact width, where a form sheet becomes a page sheet, the result can be read at half height with the options above it.
        // In a regular width it stays a centred form sheet of its preferred size, since iPadOS would otherwise honour the detents too.
        // The window decides, because a presenter in the sidebar column is compact even on a wide iPad.
        if (presenter.view.window ?? presenter.view).traitCollection.horizontalSizeClass == .compact, let sheet = navigationController.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        let coordinator = CitationBibliographyExportCoordinator(
            itemIds: itemIds,
            libraryId: libraryId,
            title: title,
            navigationController: navigationController,
            controllers: controllers
        )
        coordinator.parentCoordinator = parent
        parent.childCoordinators.append(coordinator)
        coordinator.start(animated: false)
        presenter.present(navigationController, animated: true, completion: nil)
    }

    init(itemIds: [String], libraryId: LibraryIdentifier, title: String?, navigationController: NavigationViewController, controllers: Controllers) {
        self.itemIds = itemIds
        self.libraryId = libraryId
        self.title = title
        self.navigationController = navigationController
        self.controllers = controllers
        childCoordinators = []

        super.init()

        navigationController.dismissHandler = { [weak self] in
            guard let self else { return }
            viewModel?.process(action: .endSession)
            parentCoordinator?.childDidFinish(self)
        }
    }

    func start(animated: Bool) {
        guard let citationController = controllers.userControllers?.citationController else { return }

        let style: Style
        if let rStyle = try? controllers.bundledDataStorage.perform(request: ReadStyleDbRequest(identifier: Defaults.shared.exportStyleId), on: .main),
           let _style = Style(rStyle: rStyle) {
            style = _style
        } else {
            style = Style(identifier: "", dependencyId: nil, title: L10n.unknown, updated: Date(), href: URL(fileURLWithPath: ""),
                          filename: "", supportsBibliography: false, isNoteStyle: false, defaultLocale: nil)
        }

        let state = CitationBibliographyExportState(
            itemIds: itemIds,
            libraryId: libraryId,
            title: title,
            selectedStyle: style,
            recentStyles: style.identifier.isEmpty ? [] : CitationBibliographyExportActionHandler.recentStyles(with: style, dbStorage: controllers.bundledDataStorage),
            selectedLocaleId: style.defaultLocale ?? Defaults.shared.exportLocaleId,
            languagePickerEnabled: style.defaultLocale == nil,
            selectedMode: Defaults.shared.exportOutputMode
        )
        var handler = CitationBibliographyExportActionHandler(citationController: citationController, bundledDataStorage: controllers.bundledDataStorage)
        handler.coordinatorDelegate = self
        let viewModel = ViewModel(initialState: state, handler: handler)
        self.viewModel = viewModel

        let controller = CitationBibliographyExportViewController(viewModel: viewModel)
        controller.coordinatorDelegate = self
        navigationController?.setViewControllers([controller], animated: animated)
    }
}

extension CitationBibliographyExportCoordinator: CitationBibliographyExportCoordinatorDelegate {
    func showStylePicker(picked: @escaping (Style) -> Void) {
        let handler = StylePickerActionHandler(
            dbStorage: controllers.bundledDataStorage,
            citationController: controllers.userControllers?.citationController,
            preview: .init(itemKey: itemIds.first, libraryId: libraryId, localeId: viewModel?.state.localeId ?? Defaults.shared.exportLocaleId)
        )
        let state = StylePickerState(selected: Defaults.shared.exportStyleId)
        let viewModel = ViewModel(initialState: state, handler: handler)

        let controller = UIHostingController(rootView: StylePickerView(picked: picked).environmentObject(viewModel))
        controller.title = L10n.Citation.style
        navigationController?.pushViewController(controller, animated: true)
    }

    func showLanguagePicker(picked: @escaping (ExportLocale) -> Void) {
        let handler = ExportLocalePickerActionHandler(fileStorage: controllers.fileStorage)
        let state = ExportLocalePickerState(selected: Defaults.shared.exportLocaleId)
        let viewModel = ViewModel(initialState: state, handler: handler)

        let controller = UIHostingController(rootView: ExportLocalePickerView(picked: picked).environmentObject(viewModel))
        controller.title = L10n.Citation.language
        navigationController?.pushViewController(controller, animated: true)
    }

    func copied(mode: CitationBibliographyExportState.OutputMode) {
        let window = navigationController?.presentingViewController?.view.window
        navigationController?.dismiss(animated: true) {
            guard let window else { return }
            CopyConfirmationBanner.show(in: window, message: mode == .bibliography ? L10n.Citation.bibliographyCopied : L10n.Citation.citationCopied)
        }
    }

    func share(output: CitationBibliographyExportState.Output, from button: UIBarButtonItem) {
        guard let navigationController else { return }
        let item: Any
        switch output {
        case .file(let url):
            item = url

        case .text(let text):
            item = text
        }
        let controller = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        controller.popoverPresentationController?.sourceItem = button
        controller.completionWithItemsHandler = { [weak self] _, completed, _, _ in
            guard completed else { return }
            self?.cancel()
        }
        navigationController.present(controller, animated: true, completion: nil)
    }

    func print(formatter: UIPrintFormatter, jobName: String, from button: UIBarButtonItem) {
        let printInfo = UIPrintInfo(dictionary: nil)
        printInfo.outputType = .general
        printInfo.jobName = jobName

        let controller = UIPrintInteractionController.shared
        controller.printInfo = printInfo
        controller.printFormatter = formatter
        controller.present(from: button, animated: true) { _, _, error in
            if let error {
                DDLogError("CitationBibliographyExportCoordinator: can't print - \(error)")
            }
        }
    }

    func cancel() {
        navigationController?.dismiss(animated: true, completion: nil)
    }
}
