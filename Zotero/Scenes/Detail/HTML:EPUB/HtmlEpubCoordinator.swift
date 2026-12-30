//
//  HtmlEpubCoordinator.swift
//  Zotero
//
//  Created by Michal Rentka on 28.09.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import SafariServices
import SwiftUI
import UIKit

import CocoaLumberjackSwift
import RxSwift

protocol HtmlEpubReaderCoordinatorDelegate: ReaderCoordinatorDelegate, ReaderSidebarCoordinatorDelegate, ReadAloudCoordinatorDelegate {
    func showDocumentChangedAlert(completed: @escaping () -> Void)
    func show(url: URL)
    func show(error: PDFDocumentExporter.Error)
    func share(url: URL, barButton: UIBarButtonItem)
    func showReadingMode(userInterfaceStyle: UIUserInterfaceStyle, sourceContext: ReadingModeSourceContext)
    /// Opens the citation composer for the document's item, cited at `pageLabel`, offering to quote the document's annotations.
    func showCitation(for itemId: String, libraryId: LibraryIdentifier, pageLabel: String?, attachmentKey: String)
    /// Copies the selected text as a quotation followed by its citation at `pageLabel`.
    func copyQuotation(using presenter: UIViewController, text: String, pageLabel: String?, itemId: String, libraryId: LibraryIdentifier)
    func copyCitation(using presenter: UIViewController, for itemId: String, libraryId: LibraryIdentifier)
    func copyBibliography(using presenter: UIViewController, for itemId: String, libraryId: LibraryIdentifier)
    func showCiteExport(using presenter: UIViewController, for itemId: String, libraryId: LibraryIdentifier)
    func showSearch(
        viewModel: ViewModel<HtmlEpubReaderActionHandler>,
        documentController: ReaderDocumentViewController,
        text: String?,
        sender: UIBarButtonItem,
        userInterfaceStyle: UIUserInterfaceStyle
    )
}

final class HtmlEpubCoordinator: ReaderCoordinator {
    weak var parentCoordinator: Coordinator?
    var childCoordinators: [Coordinator]
    weak var navigationController: UINavigationController?
    var searchController: DocumentSearchViewController?

    private let key: String
    private let parentKey: String?
    private let libraryId: LibraryIdentifier
    private let url: URL
    private let readerURL: URL?
    private let preselectedAnnotationKey: String?
    private let initialPageIndex: Int?
    private let initialPreviewRects: [CGRect]?
    private let kind: HtmlEpubReaderState.Kind
    private let pageRegionRenderer: PDFPageRegionRenderer?
    private let sourceContext: ReadingModeSourceContext?
    unowned let controllers: Controllers
    let remoteVoicesController: RemoteVoicesController
    private let disposeBag: DisposeBag

    init(
        key: String,
        parentKey: String?,
        libraryId: LibraryIdentifier,
        url: URL,
        readerURL: URL?,
        preselectedAnnotationKey: String?,
        initialPageIndex: Int? = nil,
        initialPreviewRects: [CGRect]? = nil,
        kind: HtmlEpubReaderState.Kind = .document,
        pageRegionRenderer: PDFPageRegionRenderer? = nil,
        sourceContext: ReadingModeSourceContext? = nil,
        navigationController: NavigationViewController,
        controllers: Controllers
    ) {
        self.kind = kind
        self.pageRegionRenderer = pageRegionRenderer
        self.sourceContext = sourceContext
        self.key = key
        self.parentKey = parentKey
        self.libraryId = libraryId
        self.url = url
        self.readerURL = readerURL
        self.preselectedAnnotationKey = preselectedAnnotationKey
        self.initialPageIndex = initialPageIndex
        self.initialPreviewRects = initialPreviewRects
        self.navigationController = navigationController
        self.controllers = controllers
        remoteVoicesController = RemoteVoicesController(apiClient: controllers.apiClient)
        childCoordinators = []
        disposeBag = DisposeBag()

        navigationController.dismissHandler = { [weak self] in
            guard let self else { return }
            parentCoordinator?.childDidFinish(self)
        }
    }

    deinit {
        DDLogInfo("HtmlEpubCoordinator: deinitialized")
    }

    func start(animated: Bool) {
        let username = Defaults.shared.username
        guard let userControllers = controllers.userControllers,
              let userId = controllers.sessionController.sessionData?.userId,
              !username.isEmpty,
              let parentNavigationController = parentCoordinator?.navigationController
        else { return }

        let dbStorage = userControllers.dbStorage
        // Reading mode shares the settings of the reader which opened it.
        let settings = sourceContext.map({ HtmlEpubSettings(appearance: $0.appearance) }) ?? Defaults.shared.htmlEpubSettings
        let handler = HtmlEpubReaderActionHandler(
            dbStorage: dbStorage,
            schemaController: controllers.schemaController,
            htmlAttributedStringConverter: controllers.htmlAttributedStringConverter,
            dateParser: controllers.dateParser,
            fileStorage: controllers.fileStorage,
            idleTimerController: controllers.idleTimerController,
            lastReadWatcher: userControllers.lastReadWatcher
        )
        let state = HtmlEpubReaderState(
            readerURL: readerURL,
            kind: kind,
            initialPageIndex: sourceContext?.initialPageIndex ?? initialPageIndex,
            initialPreviewRects: initialPreviewRects,
            url: url,
            key: key,
            parentKey: parentKey,
            title: try? dbStorage.perform(request: ReadFilenameDbRequest(libraryId: libraryId, key: key), on: .main),
            preselectedAnnotationKey: preselectedAnnotationKey ?? sourceContext?.selectedAnnotationKey,
            settings: settings,
            libraryId: libraryId,
            userId: userId,
            username: username,
            interfaceStyle: sourceContext?.interfaceStyle ??
                (settings.appearance == .automatic ? parentNavigationController.view.traitCollection.userInterfaceStyle : settings.appearance.userInterfaceStyle)
        )
        let controller = HtmlEpubReaderViewController(
            viewModel: ViewModel(initialState: state, handler: handler),
            compactSize: parentNavigationController.traitCollection.isCompactReaderWidth(size: parentNavigationController.view.frame.size),
            dbStorage: dbStorage,
            documentWorkerController: userControllers.documentWorkerController,
            speechPlaybackOwnership: controllers.speechPlaybackOwnership,
            remoteVoicesController: remoteVoicesController,
            documentPreviewController: controllers.documentPreviewController,
            pageRegionRenderer: pageRegionRenderer,
            sourceContext: sourceContext
        )
        controller.coordinatorDelegate = self
        // In standalone reading mode there is no document to switch back to, so turning reading mode off closes the
        // reader and returns to the reader of the source document.
        controller.onCloseStandaloneReadingMode = { [weak self] in
            self?.navigationController?.presentingViewController?.dismiss(animated: false)
        }
        navigationController?.setViewControllers([controller], animated: false)
    }
}

extension HtmlEpubCoordinator: HtmlEpubReaderCoordinatorDelegate {
    func showSearch(
        viewModel: ViewModel<HtmlEpubReaderActionHandler>,
        documentController: ReaderDocumentViewController,
        text: String?,
        sender: UIBarButtonItem,
        userInterfaceStyle: UIUserInterfaceStyle
    ) {
        showSearch(text: text, sender: sender, userInterfaceStyle: userInterfaceStyle) {
            HtmlEpubSearchHandler(viewModel: viewModel, documentController: documentController)
        }
    }

    func showDocumentChangedAlert(completed: @escaping () -> Void) {
        let controller = UIAlertController(title: L10n.warning, message: L10n.Errors.Pdf.documentChanged, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel, handler: { _ in completed() }))
        navigationController?.present(controller, animated: true)
    }

    func show(url: URL) {
        (parentCoordinator as? DetailCoordinator)?.show(url: url)
    }

    func show(error: PDFDocumentExporter.Error) {
        let message: String
        switch error {
        case .filenameMissing:
            message = "Could not find attachment item."

        case .fileError:
            message = "Could not create PDF file."

        case .pdfError:
            message = "Could not export PDF file."
        }
        let controller = UIAlertController(title: L10n.error, message: message, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel, handler: nil))
        navigationController?.present(controller, animated: true)
    }

    func share(url: URL, barButton: UIBarButtonItem) {
        share(item: url, sourceItem: barButton)
    }

    func showReadingMode(userInterfaceStyle: UIUserInterfaceStyle, sourceContext: ReadingModeSourceContext) {
        DDLogInfo("HtmlEpubCoordinator: show reading mode")
        guard let detailCoordinator = parentCoordinator as? DetailCoordinator else { return }
        // Figures, equations and tables of reading mode are images of page regions. The reader in the web view can't hand those over, so they
        // are rendered from the file by the document worker.
        let pageRegionRenderer: PDFPageRegionRenderer?
        do {
            pageRegionRenderer = try PDFWorkerPageRegionRenderer(url: url, password: sourceContext.documentPassword)
        } catch let error {
            DDLogError("HtmlEpubCoordinator: can't create page region renderer - \(error)")
            pageRegionRenderer = nil
        }
        let controller = detailCoordinator.createHtmlEpubController(
            key: key,
            parentKey: parentKey,
            libraryId: libraryId,
            url: url,
            readerURL: nil,
            kind: .standaloneReadingMode(sourceType: "pdf"),
            pageRegionRenderer: pageRegionRenderer,
            sourceContext: sourceContext
        )
        controller.overrideUserInterfaceStyle = userInterfaceStyle
        navigationController?.present(controller, animated: false, completion: nil)
    }

    func showCitation(for itemId: String, libraryId: LibraryIdentifier, pageLabel: String?, attachmentKey: String) {
        (parentCoordinator as? DetailCoordinator)?.showCitation(
            using: navigationController,
            for: [itemId],
            libraryId: libraryId,
            locator: pageLabel,
            annotationsSource: CitationComposerState.AnnotationsSource(attachmentKey: attachmentKey, parentKey: itemId),
            delegate: self
        )
    }

    func copyQuotation(using presenter: UIViewController, text: String, pageLabel: String?, itemId: String, libraryId: LibraryIdentifier) {
        (parentCoordinator as? DetailCoordinator)?.copyQuotation(using: presenter, text: text, pageLabel: pageLabel, for: itemId, libraryId: libraryId, delegate: self)
    }

    func copyCitation(using presenter: UIViewController, for itemId: String, libraryId: LibraryIdentifier) {
        (parentCoordinator as? DetailCoordinator)?.copyCitation(using: presenter, for: [itemId], libraryId: libraryId, delegate: self)
    }

    func copyBibliography(using presenter: UIViewController, for itemId: String, libraryId: LibraryIdentifier) {
        (parentCoordinator as? DetailCoordinator)?.copyBibliography(using: presenter, for: [itemId], libraryId: libraryId, delegate: self)
    }

    func showCiteExport(using presenter: UIViewController, for itemId: String, libraryId: LibraryIdentifier) {
        (parentCoordinator as? DetailCoordinator)?.showCiteExport(using: presenter, for: [itemId], libraryId: libraryId)
    }
}

extension HtmlEpubCoordinator: DetailCitationCoordinatorDelegate {
    func showCitationPreviewError(using presenter: UINavigationController, errorMessage: String) {
        (parentCoordinator as? DetailCoordinator)?.showCitationPreviewError(using: presenter, errorMessage: errorMessage)
    }

    func showMissingStyleError(using presenter: UINavigationController?) {
        (parentCoordinator as? DetailCoordinator)?.showMissingStyleError(using: navigationController)
    }
}

extension HtmlEpubCoordinator: DetailCopyBibliographyCoordinatorDelegate { }
