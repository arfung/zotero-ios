//
//  DetailCoordinator.swift
//  Zotero
//
//  Created by Michal Rentka on 12/03/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import AVFoundation
import AVKit
import MobileCoreServices
import UIKit
import SafariServices
import SwiftUI

import Alamofire
import CocoaLumberjackSwift
import RealmSwift
import RxSwift
import SwiftyGif

protocol DetailCoordinatorAttachmentProvider {
    func attachment(for key: String, parentKey: String?, libraryId: LibraryIdentifier) -> (Attachment, UIPopoverPresentationControllerSourceItem)?
}

protocol DetailMissingStyleErrorDelegate: AnyObject {
    func showMissingStyleError(using presenter: UINavigationController?)
}

protocol DetailCitationCoordinatorDelegate: DetailMissingStyleErrorDelegate {
    func showCitationPreviewError(using presenter: UINavigationController, errorMessage: String)
}

protocol DetailCopyBibliographyCoordinatorDelegate: DetailMissingStyleErrorDelegate { }

/// Ways of adding an item to the items list.
enum ItemsAddAction {
    case lookup
    case barcode
    case manual
    case note
    case file
}

protocol DetailItemsCoordinatorDelegate: AnyObject {
    var displayTitle: String { get }
    func showCollectionsPicker(in library: Library, cancelled: @escaping () -> Void, completed: @escaping (Set<String>) -> Void)
    func showItemDetail(for type: ItemDetailState.DetailType, libraryId: LibraryIdentifier, scrolledToKey childKey: String?, animated: Bool)
    func showAttachmentError(_ error: Error)
    func showAddActions(viewModel: ViewModel<ItemsActionHandler>, button: UIBarButtonItem)
    func perform(addAction: ItemsAddAction, viewModel: ViewModel<ItemsActionHandler>)
    func show(url: URL)
    func show(doi: String)
    func showWebpage(url: URL, parentKey: String?, libraryId: LibraryIdentifier, forSaving: Bool)
    func showWebpage(doi: String, parentKey: String?, libraryId: LibraryIdentifier)
    func showDeletionQuestion(count: Int, confirmAction: @escaping () -> Void, cancelAction: @escaping () -> Void)
    func showRemoveFromCollectionQuestion(count: Int, cancelAction: @escaping () -> Void, confirmAction: @escaping () -> Void)
    func showCitation(
        using presenter: UIViewController?,
        for itemIds: [String],
        libraryId: LibraryIdentifier,
        locator: String?,
        annotationsSource: CitationComposerState.AnnotationsSource?,
        delegate: DetailCitationCoordinatorDelegate?
    )
    func copyBibliography(using presenter: UIViewController, for itemIds: [String], libraryId: LibraryIdentifier, delegate: DetailCopyBibliographyCoordinatorDelegate?)
    func copyCitation(using presenter: UIViewController, for itemIds: [String], libraryId: LibraryIdentifier)
    func showCiteExport(for itemIds: [String], libraryId: LibraryIdentifier)
    func showExport(using presenter: UIViewController?, for itemIds: [String], libraryId: LibraryIdentifier)
    func showReport(using presenter: UIViewController?, for itemIds: [String], libraryId: LibraryIdentifier)
    func showShare(using presenter: UIViewController, button: UIBarButtonItem?, for itemIds: [String], libraryId: LibraryIdentifier)
    func copyNotes(using presenter: UIViewController, for itemIds: [String], libraryId: LibraryIdentifier)
    func showAttachment(key: String, parentKey: String?, libraryId: LibraryIdentifier, readerURL: URL?)
    func show(error: ItemsError)
    func showFilters(filters: [ItemsFilter], filtersDelegate: BaseItemsViewController, button: UIBarButtonItem)
    func dismissFilters()
    func showLookup()
    func showAdvancedSearch(search: AdvancedSearch?, library: Library, collection: Collection, apply: @escaping (AdvancedSearch?) -> Void)
}

protocol DetailItemDetailCoordinatorDelegate: AnyObject {
    func showAttachmentPicker(save: @escaping ([URL]) -> Void)
    func showTagPicker(libraryId: LibraryIdentifier, selected: Set<String>, picked: @escaping ([Tag]) -> Void)
    func showTypePicker(selected: String, picked: @escaping (String) -> Void)
    func show(url: URL)
    func show(doi: String)
    func showWebpage(url: URL, parentKey: String?, libraryId: LibraryIdentifier, forSaving: Bool)
    func showWebpage(doi: String, parentKey: String?, libraryId: LibraryIdentifier)
    func showCreatorCreation(for itemType: String, saved: @escaping CreatorEditSaveAction)
    func showCreatorEditor(for creator: ItemDetailState.Creator, itemType: String, saved: @escaping CreatorEditSaveAction, deleted: @escaping CreatorEditDeleteAction)
    func showAttachmentError(_ error: Error)
    func showDeletedAlertForItem(key: String, completion: @escaping (Bool) -> Void)
    /// Removes the item info, which has nothing to show any more.
    func hide(itemDetail controller: ItemDetailViewController)
    func show(error: ItemDetailError, viewModel: ViewModel<ItemDetailActionHandler>)
    func showDataReloaded(completion: @escaping () -> Void)
    func showAttachment(key: String, parentKey: String?, libraryId: LibraryIdentifier, readerURL: URL?)
    func show(collection: Collection, libraryId: LibraryIdentifier)
    func show(library: LibraryIdentifier)
}

protocol DetailNoteEditorCoordinatorDelegate: AnyObject {
    func showNote(library: Library, kind: NoteEditorKind, text: String, tags: [Tag], parentTitleData: NoteEditorState.TitleData?, title: String?, saveCallback: ((Note) -> Void)?)
}

protocol ItemsTagFilterDelegate: AnyObject {
    var delegate: FiltersDelegate? { get set }

    func clearSelection()
    func itemsDidChange(filters: [ItemsFilter], collectionId: CollectionIdentifier, libraryId: LibraryIdentifier)
}

class EmptyTransitioningDelegate: NSObject, UIViewControllerTransitioningDelegate {}

final class DetailCoordinator: Coordinator {
    weak var parentCoordinator: Coordinator?
    var childCoordinators: [Coordinator]
    private var transitionDelegate: EmptyTransitioningDelegate?
    private unowned let mainCoordinatorDelegate: MainCoordinatorDelegate
    weak var itemsTagFilterDelegate: ItemsTagFilterDelegate?
    weak var navigationController: UINavigationController?
    private var tmpAudioDelegate: AVPlayerDelegate?

    let collection: Collection
    let libraryId: LibraryIdentifier
    let searchItemKeys: [String]?
    private unowned let controllers: Controllers
    private let disposeBag: DisposeBag

    init(
        libraryId: LibraryIdentifier,
        collection: Collection,
        searchItemKeys: [String]?,
        navigationController: UINavigationController,
        mainCoordinatorDelegate: MainCoordinatorDelegate,
        itemsTagFilterDelegate: ItemsTagFilterDelegate?,
        controllers: Controllers
    ) {
        self.libraryId = libraryId
        self.collection = collection
        self.searchItemKeys = searchItemKeys
        self.navigationController = navigationController
        self.mainCoordinatorDelegate = mainCoordinatorDelegate
        self.itemsTagFilterDelegate = itemsTagFilterDelegate
        self.controllers = controllers
        self.childCoordinators = []
        self.disposeBag = DisposeBag()
    }

    deinit {
        DDLogInfo("DetailCoordinator: deinitialized")
    }

    func start(animated: Bool) {
        guard let userControllers = controllers.userControllers else { return }
        DDLogInfo("DetailCoordinator: show items for \(collection.id); \(libraryId)")

        let controller: UIViewController
        switch collection.identifier {
        case .custom(let type) where type == .trash:
            controller = createTrashViewController(libraryId: libraryId, itemsTagFilterDelegate: itemsTagFilterDelegate, controllers: controllers)

        case .collection, .search, .custom:
            controller = createItemsViewController(
                collection: collection,
                libraryId: libraryId,
                searchItemKeys: searchItemKeys,
                itemsTagFilterDelegate: itemsTagFilterDelegate,
                controllers: controllers
            )
        }

        navigationController?.setViewControllers([controller], animated: animated)

        func createTrashViewController(libraryId: LibraryIdentifier, itemsTagFilterDelegate: ItemsTagFilterDelegate?, controllers: Controllers) -> TrashViewController {
            itemsTagFilterDelegate?.clearSelection()

            let searchTerm = searchItemKeys?.joined(separator: " ")
            let sortType = Defaults.shared.itemsSortType
            let downloadBatchData = ItemsState.DownloadBatchData(batchData: userControllers.fileDownloader.batchData)
            let state = TrashState(libraryId: libraryId, sortType: sortType, searchTerm: searchTerm, filters: [], downloadBatchData: downloadBatchData)
            let handler = TrashActionHandler(
                dbStorage: userControllers.dbStorage,
                schemaController: controllers.schemaController,
                fileStorage: controllers.fileStorage,
                fileDownloader: userControllers.fileDownloader,
                urlDetector: controllers.urlDetector,
                htmlAttributedStringConverter: controllers.htmlAttributedStringConverter,
                fileCleanupController: userControllers.fileCleanupController
            )
            let controller = TrashViewController(viewModel: ViewModel(initialState: state, handler: handler), controllers: controllers, coordinatorDelegate: self)
            controller.tagFilterDelegate = itemsTagFilterDelegate
            itemsTagFilterDelegate?.delegate = controller
            return controller
        }

        func createItemsViewController(
            collection: Collection,
            libraryId: LibraryIdentifier,
            searchItemKeys: [String]?,
            itemsTagFilterDelegate: ItemsTagFilterDelegate?,
            controllers: Controllers
        ) -> ItemsViewController {
            itemsTagFilterDelegate?.clearSelection()

            let searchTerm = searchItemKeys?.joined(separator: " ")
            let downloadBatchData = ItemsState.DownloadBatchData(batchData: userControllers.fileDownloader.batchData)
            let remoteDownloadBatchData = ItemsState.DownloadBatchData(batchData: userControllers.remoteFileDownloader.batchData)
            let identifierLookupBatchData = ItemsState.IdentifierLookupBatchData(batchData: userControllers.identifierLookupController.batchData)
            let sortType = Defaults.shared.itemsSortType
            let state = ItemsState(
                collection: collection,
                libraryId: libraryId,
                sortType: sortType,
                searchTerm: searchTerm,
                filters: [],
                downloadBatchData: downloadBatchData,
                remoteDownloadBatchData: remoteDownloadBatchData,
                identifierLookupBatchData: identifierLookupBatchData,
                error: nil
            )
            let handler = ItemsActionHandler(
                dbStorage: userControllers.dbStorage,
                fileStorage: controllers.fileStorage,
                schemaController: controllers.schemaController,
                urlDetector: controllers.urlDetector,
                fileDownloader: userControllers.fileDownloader,
                fileCleanupController: userControllers.fileCleanupController,
                syncScheduler: userControllers.syncScheduler,
                htmlAttributedStringConverter: controllers.htmlAttributedStringConverter,
                recognizerController: userControllers.recognizerController
            )
            let controller = ItemsViewController(viewModel: ViewModel(initialState: state, handler: handler), controllers: controllers, coordinatorDelegate: self)
            controller.tagFilterDelegate = itemsTagFilterDelegate
            itemsTagFilterDelegate?.delegate = controller
            return controller
        }
    }

    func showAttachment(key: String, parentKey: String?, libraryId: LibraryIdentifier, readerURL: URL?) {
        guard let (attachment, sourceItem) = navigationController?.viewControllers.reversed()
            .compactMap({ ($0 as? DetailCoordinatorAttachmentProvider)?.attachment(for: key, parentKey: parentKey, libraryId: libraryId) })
            .first
        else { return }
        show(attachment: attachment, parentKey: parentKey, libraryId: libraryId, sourceItem: sourceItem, readerURL: readerURL)
    }

    private func show(attachment: Attachment, parentKey: String?, libraryId: LibraryIdentifier, sourceItem: UIPopoverPresentationControllerSourceItem, readerURL: URL?) {
        switch attachment.type {
        case .url(let url):
            showWebpage(url: url, parentKey: parentKey, libraryId: libraryId, forSaving: false)

        case .file(let filename, let contentType, _, _, _):
            let file = Files.attachmentFile(in: libraryId, key: attachment.key, filename: filename, contentType: contentType)
            let url = file.createUrl()

            switch contentType {
            case "application/pdf":
                DDLogInfo("DetailCoordinator: show PDF \(attachment.key)")
                showPdf(at: url, key: attachment.key, parentKey: parentKey, libraryId: libraryId)

            case "text/html", "application/epub+zip":
                DDLogInfo("DetailCoordinator: show HTML / EPUB \(attachment.key)")
                showHtmlEpubReader(for: url, key: attachment.key, parentKey: parentKey, libraryId: libraryId, readerURL: readerURL)

            case "text/plain":
                let text = try? String(contentsOf: url, encoding: .utf8)
                if let text = text {
                    DDLogInfo("DetailCoordinator: show plain text \(attachment.key)")
                    show(text: text, title: filename)
                } else {
                    DDLogInfo("DetailCoordinator: share plain text \(attachment.key)")
                    share(item: url, sourceItem: sourceItem)
                }

            case _ where contentType.contains("image"):
                let image = (contentType == "image/gif") ? (try? Data(contentsOf: url)).flatMap({ try? UIImage(gifData: $0) }) : UIImage(contentsOfFile: url.path)
                if let image = image {
                    DDLogInfo("DetailCoordinator: show image \(attachment.key)")
                    show(image: image, title: filename)
                } else {
                    DDLogInfo("DetailCoordinator: share image \(attachment.key)")
                    share(item: url, sourceItem: sourceItem)
                }

            default:
                Task { @MainActor in
                    let isPlayable = (try? await AVURLAsset(url: url).load(.isPlayable)) ?? false
                    if isPlayable {
                        DDLogInfo("DetailCoordinator: show video \(attachment.key)")
                        self.showVideo(for: url)
                    } else {
                        DDLogInfo("DetailCoordinator: share attachment \(attachment.key)")
                        self.share(item: file.createUrl(), sourceItem: sourceItem)
                    }
                }
            }
        }
    }

    private func show(text: String, title: String) {
        let controller = TextPreviewViewController(text: text, title: title)
        let navigationController = UINavigationController(rootViewController: controller)
        navigationController.modalPresentationStyle = .fullScreen
        self.navigationController?.present(navigationController, animated: true, completion: nil)
    }

    private func show(image: UIImage, title: String) {
        let controller = ImagePreviewViewController(image: image, title: title)
        let navigationController = UINavigationController(rootViewController: controller)
        navigationController.modalPresentationStyle = .fullScreen
        self.navigationController?.present(navigationController, animated: true, completion: nil)
    }

    private func showVideo(for url: URL) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch let error {
            DDLogError("DetailCoordinator: can't set audio session - \(error)")
        }

        let delegate = AVPlayerDelegate { [weak self] in
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            self?.tmpAudioDelegate = nil
        }
        tmpAudioDelegate = delegate

        let player = AVPlayer(url: url)
        let controller = AVPlayerViewController()
        controller.delegate = delegate
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.player = player
        navigationController?.present(controller, animated: true) {
            player.play()
        }
    }

    func showTagPicker(libraryId: LibraryIdentifier, selected: Set<String>, picked: @escaping ([Tag]) -> Void) {
        self.showTagPicker(libraryId: libraryId, selected: selected, userInterfaceStyle: nil, navigationController: self.navigationController, picked: picked)
    }

    func showTagPicker(libraryId: LibraryIdentifier, selected: Set<String>, userInterfaceStyle: UIUserInterfaceStyle?, navigationController: UINavigationController?, picked: @escaping ([Tag]) -> Void) {
        guard let navigationController, let dbStorage = self.controllers.userControllers?.dbStorage else { return }

        DDLogInfo("DetailCoordinator: show tag picker for \(libraryId)")

        let state = TagPickerState(libraryId: libraryId, selectedTags: selected)
        let handler = TagPickerActionHandler(dbStorage: dbStorage)
        let viewModel = ViewModel(initialState: state, handler: handler)
        let tagController = TagPickerViewController(viewModel: viewModel, saveAction: picked)

        let controller = UINavigationController(rootViewController: tagController)
        if let userInterfaceStyle = userInterfaceStyle {
            controller.overrideUserInterfaceStyle = userInterfaceStyle
        }
        controller.isModalInPresentation = true
        controller.modalPresentationStyle = .formSheet
        navigationController.present(controller, animated: true, completion: nil)
    }

    func createPDFController(
        key: String,
        parentKey: String?,
        libraryId: LibraryIdentifier,
        url: URL,
        page: Int? = nil,
        preselectedAnnotationKey: String? = nil,
        previewRects: [CGRect]? = nil
    ) -> NavigationViewController {
        // The PDFKit reader is shown by the same reader as PDF.js, its gate includes this one
        if FeatureGates.enabled.contains(.pdfjsReader) {
            return createHtmlEpubController(
                key: key,
                parentKey: parentKey,
                libraryId: libraryId,
                url: url,
                readerURL: nil,
                preselectedAnnotationKey: preselectedAnnotationKey,
                initialPageIndex: page,
                initialPreviewRects: previewRects
            )
        }

        let navigationController = NavigationViewController()
        navigationController.modalPresentationStyle = .fullScreen

        let coordinator = PDFCoordinator(
            key: key,
            parentKey: parentKey,
            libraryId: libraryId,
            url: url,
            page: page,
            preselectedAnnotationKey: preselectedAnnotationKey,
            previewRects: previewRects,
            navigationController: navigationController,
            controllers: controllers
        )
        coordinator.parentCoordinator = self
        childCoordinators.append(coordinator)
        coordinator.start(animated: false)

        return navigationController
    }

    func createHtmlEpubController(
        key: String,
        parentKey: String?,
        libraryId: LibraryIdentifier,
        url: URL,
        readerURL: URL?,
        preselectedAnnotationKey: String? = nil,
        initialPageIndex: Int? = nil,
        initialPreviewRects: [CGRect]? = nil,
        kind: HtmlEpubReaderState.Kind = .document,
        pageRegionRenderer: PDFPageRegionRenderer? = nil,
        sourceContext: ReadingModeSourceContext? = nil
    ) -> NavigationViewController {
        let navigationController = NavigationViewController()
        navigationController.modalPresentationStyle = .fullScreen
        let coordinator = HtmlEpubCoordinator(
            key: key,
            parentKey: parentKey,
            libraryId: libraryId,
            url: url,
            readerURL: readerURL,
            preselectedAnnotationKey: preselectedAnnotationKey,
            initialPageIndex: initialPageIndex,
            initialPreviewRects: initialPreviewRects,
            kind: kind,
            pageRegionRenderer: pageRegionRenderer,
            sourceContext: sourceContext,
            navigationController: navigationController,
            controllers: controllers
        )
        coordinator.parentCoordinator = self
        self.childCoordinators.append(coordinator)
        coordinator.start(animated: false)
        return navigationController
    }

    private func showPdf(at url: URL, key: String, parentKey: String?, libraryId: LibraryIdentifier) {
        let controller = createPDFController(key: key, parentKey: parentKey, libraryId: libraryId, url: url)
        navigationController?.present(controller, animated: true, completion: nil)
    }

    private func showHtmlEpubReader(for url: URL, key: String, parentKey: String?, libraryId: LibraryIdentifier, readerURL: URL?) {
        let controller = createHtmlEpubController(key: key, parentKey: parentKey, libraryId: libraryId, url: url, readerURL: readerURL)
        self.navigationController?.present(controller, animated: true, completion: nil)
    }

    func show(doi: String) {
        guard let url = URL(string: "https://doi.org/\(doi)") else { return }
        DDLogInfo("DetailCoordinator: show DOI \(doi)")
        self.showWeb(url: url)
    }

    func show(url: URL) {
        DDLogInfo("DetailCoordinator: show url \(url.absoluteString)")

        if !Defaults.shared.openLinksInExternalBrowser || !controllers.urlDetector.isUrl(string: url.absoluteString) {
            showWeb(url: url)
            return
        }

        var fixedUrl = url
        if url.scheme == nil {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.scheme = "https"
            fixedUrl = components?.url ?? url
        }
        UIApplication.shared.open(fixedUrl)
    }

    /// Shows a webpage of an item in the app's own browser, from which a snapshot of the page can be saved to the item. Other links, and items
    /// that can't have files added, open as usual.
    /// - parameter forSaving: Whether the page is opened to save a snapshot of it, rather than from a link, which follows the setting to open
    ///   links in the default browser.
    func showWebpage(url: URL, parentKey: String?, libraryId: LibraryIdentifier, forSaving: Bool) {
        guard forSaving || !Defaults.shared.openLinksInExternalBrowser, let parentKey, canSaveSnapshot(of: url, to: parentKey, libraryId: libraryId) else {
            show(url: url)
            return
        }
        showSnapshotBrowser(url: url, parentKey: parentKey, libraryId: libraryId)
    }

    func showWebpage(doi: String, parentKey: String?, libraryId: LibraryIdentifier) {
        guard let url = URL(string: "https://doi.org/\(doi)") else { return }
        guard !Defaults.shared.openLinksInExternalBrowser, let parentKey, canSaveSnapshot(of: url, to: parentKey, libraryId: libraryId) else {
            show(doi: doi)
            return
        }
        DDLogInfo("DetailCoordinator: show DOI \(doi)")
        showSnapshotBrowser(url: url, parentKey: parentKey, libraryId: libraryId)
    }

    private func canSaveSnapshot(of url: URL, to parentKey: String, libraryId: LibraryIdentifier) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil, let dbStorage = controllers.userControllers?.dbStorage,
              let library = try? dbStorage.perform(request: ReadLibraryDbRequest(libraryId: libraryId), on: .main), library.metadataAndFilesEditable,
              let item = try? dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: parentKey), on: .main)
        else { return false }
        return item.rawType != ItemTypes.attachment && item.rawType != ItemTypes.note
    }

    private func showSnapshotBrowser(url: URL, parentKey: String, libraryId: LibraryIdentifier) {
        DDLogInfo("DetailCoordinator: show snapshot browser")
        let controller = WebpageSnapshotBrowserViewController(
            url: url,
            save: { [weak self] snapshot in
                guard let self else { throw WebpageSnapshotController.Error.pageNotRead }
                return try saveSnapshot(snapshot, parentKey: parentKey, libraryId: libraryId)
            },
            open: { [weak self] attachment, browser in
                browser.dismiss(animated: true) {
                    self?.show(attachment: attachment, parentKey: parentKey, libraryId: libraryId, sourceItem: browser.view, readerURL: nil)
                }
            }
        )
        let browserNavigationController = UINavigationController(rootViewController: controller)
        browserNavigationController.modalPresentationStyle = .fullScreen
        (navigationController?.presentedViewController ?? navigationController)?.present(browserNavigationController, animated: true)
    }

    /// Saves a snapshot as a new attachment of an item and returns the attachment.
    private func saveSnapshot(_ snapshot: WebpageSnapshotController.Snapshot, parentKey: String, libraryId: LibraryIdentifier) throws -> Attachment {
        guard let dbStorage = controllers.userControllers?.dbStorage else { throw WebpageSnapshotController.Error.pageNotRead }
        let parentTitle = try dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: parentKey), on: .main).displayTitle
        let attachment = try WebpageSnapshotController.attachment(for: snapshot, parentTitle: parentTitle, libraryId: libraryId, fileStorage: controllers.fileStorage)
        let type = controllers.schemaController.localized(itemType: ItemTypes.attachment) ?? ItemTypes.attachment
        let request = CreateAttachmentsDbRequest(attachments: [attachment], parentKey: parentKey, localizedType: type, collections: [])
        let result = try dbStorage.perform(request: request, on: .main)
        guard result.succeeded.contains(where: { $0.key == attachment.key }) else {
            DDLogError("DetailCoordinator: could not create snapshot attachment - \(result.failed)")
            throw WebpageSnapshotController.Error.pageNotRead
        }
        DDLogInfo("DetailCoordinator: saved snapshot \(attachment.key)")
        return attachment
    }

    private func showWeb(url: URL) {
        let controller = SFSafariViewController(url: url.withHttpSchemeIfMissing)
        controller.modalPresentationStyle = .fullScreen
        // Changes transition to normal modal transition instead of push from right.
        transitionDelegate = EmptyTransitioningDelegate()
        controller.transitioningDelegate = transitionDelegate
        transitionDelegate = nil
        (navigationController?.presentedViewController ?? navigationController)?.present(controller, animated: true, completion: nil)
    }

    private func showSettings(using presenter: UINavigationController, initialScreen: SettingsCoordinator.InitialScreen? = nil) {
        let navigationController = NavigationViewController()
        let containerController = ContainerViewController(rootViewController: navigationController)
        let coordinator = SettingsCoordinator(navigationController: navigationController, controllers: controllers, initialScreen: initialScreen)
        coordinator.parentCoordinator = self
        childCoordinators.append(coordinator)
        coordinator.start(animated: false)
        presenter.present(containerController, animated: true)
    }
}

extension DetailCoordinator: DetailItemsCoordinatorDelegate {
    var displayTitle: String {
        collection.name
    }

    func showAddActions(viewModel: ViewModel<ItemsActionHandler>, button: UIBarButtonItem) {
        let controller = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        controller.popoverPresentationController?.sourceItem = button

        var actions: [(String, ItemsAddAction)] = [
            (L10n.Items.lookup, .lookup),
            (L10n.Items.barcode, .barcode),
            (L10n.Items.new, .manual),
            (L10n.Items.newNote, .note)
        ]
        if viewModel.state.library.filesEditable {
            actions.append((L10n.Items.newFile, .file))
        }
        for (title, action) in actions {
            controller.addAction(UIAlertAction(title: title, style: .default, handler: { [weak self, weak viewModel] _ in
                guard let self, let viewModel else { return }
                perform(addAction: action, viewModel: viewModel)
            }))
        }

        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel, handler: nil))

        self.navigationController?.present(controller, animated: true, completion: nil)
    }

    func perform(addAction: ItemsAddAction, viewModel: ViewModel<ItemsActionHandler>) {
        switch addAction {
        case .lookup:
            showLookup(startWith: .manual(restoreLookupState: false))

        case .barcode:
            showLookup(startWith: .scanner)

        case .manual:
            let collectionsSource: ItemDetailState.DetailType.CollectionsSource?
            switch viewModel.state.collection.identifier {
            case .collection(let key):
                collectionsSource = .collectionKeys([key])

            case .search, .custom:
                collectionsSource = nil
            }
            showTypePicker(selected: "") { [weak self, weak viewModel] type in
                guard let self, let viewModel else { return }
                showItemDetail(for: .creation(type: type, child: nil, collectionsSource: collectionsSource), libraryId: viewModel.state.library.identifier, scrolledToKey: nil, animated: true)
            }

        case .note:
            showNote(library: viewModel.state.library, kind: .standaloneCreation(collection: viewModel.state.collection), saveCallback: nil)

        case .file:
            showAttachmentPicker(save: { [weak viewModel] urls in
                viewModel?.process(action: .addAttachments(urls))
            })
        }
    }

    func createNoteController(
        library: Library,
        kind: NoteEditorKind,
        text: String,
        tags: [Tag],
        parentTitleData: NoteEditorState.TitleData?,
        title: String?
    ) -> NavigationViewController {
        return createNoteController(library: library, kind: kind, text: text, tags: tags, parentTitleData: parentTitleData, title: title).0
    }

    private func createNoteController(
        library: Library,
        kind: NoteEditorKind,
        text: String,
        tags: [Tag],
        parentTitleData: NoteEditorState.TitleData?,
        title: String?
    ) -> (NavigationViewController, ViewModel<NoteEditorActionHandler>) {
        let navigationController = NavigationViewController()
        navigationController.modalPresentationStyle = .fullScreen
        navigationController.isModalInPresentation = true

        let coordinator = NoteEditorCoordinator(
            library: library,
            kind: kind,
            text: text,
            tags: tags,
            parentTitleData: parentTitleData,
            title: title,
            navigationController: navigationController,
            controllers: controllers
        )
        coordinator.parentCoordinator = self
        childCoordinators.append(coordinator)
        coordinator.start(animated: false)
        // Forced unwrapping of `viewModel` must happen after `coordinator.start(animated:)`!
        return (navigationController, coordinator.viewModel!)
    }

    func createViewController(for presentation: ItemPresentation) -> UIViewController {
        switch presentation {
        case .pdf(let library, let key, let parentKey, let url, let page, let preselectedAnnotationKey, let previewRects):
            return createPDFController(
                key: key,
                parentKey: parentKey,
                libraryId: library.identifier,
                url: url,
                page: page,
                preselectedAnnotationKey: preselectedAnnotationKey,
                previewRects: previewRects
            )

        case .html(let library, let key, let parentKey, let url, let preselectedAnnotationKey), .epub(let library, let key, let parentKey, let url, let preselectedAnnotationKey):
            return createHtmlEpubController(key: key, parentKey: parentKey, libraryId: library.identifier, url: url, readerURL: nil, preselectedAnnotationKey: preselectedAnnotationKey)

        case .note(let library, let key, let text, let tags, let parentTitleData, let title):
            let kind: NoteEditorKind = library.metadataEditable ? .edit(key: key) : .readOnly(key: key)
            return createNoteController(library: library, kind: kind, text: text, tags: tags, parentTitleData: parentTitleData, title: title)
        }
    }

    func showItemDetail(for type: ItemDetailState.DetailType, libraryId: LibraryIdentifier, scrolledToKey childKey: String?, animated: Bool) {
        guard let dbStorage = self.controllers.userControllers?.dbStorage,
              let fileDownloader = self.controllers.userControllers?.fileDownloader,
              let fileCleanupController = self.controllers.userControllers?.fileCleanupController
        else { return }

        switch type {
        case .preview(let key):
            DDLogInfo("DetailCoordinator: show item detail \(key)")

        case .duplication(let itemKey, let collectionKey):
            DDLogInfo("DetailCoordinator: show item duplication for \(itemKey); \(String(describing: collectionKey))")

        case .creation:
            DDLogInfo("DetailCoordinator: show item creation")
        }

        let state = ItemDetailState(type: type, libraryId: libraryId, preScrolledChildKey: childKey, userId: Defaults.shared.userId)
        let handler = ItemDetailActionHandler(
            apiClient: self.controllers.apiClient,
            fileStorage: self.controllers.fileStorage,
            dbStorage: dbStorage,
            schemaController: self.controllers.schemaController,
            dateParser: self.controllers.dateParser,
            urlDetector: self.controllers.urlDetector,
            fileDownloader: fileDownloader,
            fileCleanupController: fileCleanupController,
            htmlAttributedStringConverter: controllers.htmlAttributedStringConverter
        )
        let viewModel = ViewModel(initialState: state, handler: handler)

        let controller = ItemDetailViewController(viewModel: viewModel, controllers: self.controllers)
        controller.coordinatorDelegate = self
        if case .preview = type, let mainController, mainController.showsItemDetailInInspector {
            // Beside the items, with the list at its root, rather than over them.
            navigationController?.popToRootViewController(animated: animated)
            mainController.showInInspector(controller)
            itemsViewController?.inspectorDidShow(itemKey: controller.key)
            return
        }
        self.navigationController?.pushViewController(controller, animated: animated)
    }

    /// The split view this coordinator's items are in, unless they are presented elsewhere.
    private var mainController: MainViewController? {
        return navigationController?.splitViewController as? MainViewController
    }

    private var itemsViewController: ItemsViewController? {
        return navigationController?.viewControllers.first as? ItemsViewController
    }

    /// The item info moves between the column beside the items and the items' navigation stack, as the split view expands and collapses.
    func itemDetailPlacementDidChange() {
        defer {
            itemsViewController?.updateItemDetailPlacement()
        }
        guard let mainController, let navigationController else { return }
        if mainController.showsItemDetailInInspector {
            // Item info pushed over the list while collapsed goes beside it.
            guard navigationController.viewControllers.count == 2,
                  let controller = navigationController.viewControllers.last as? ItemDetailViewController,
                  controller.isPreview
            else { return }
            navigationController.popToRootViewController(animated: false)
            if controller.isEditingItem {
                // Keep unsaved edits.
                mainController.showInInspector(controller)
            } else {
                // A view moved between columns may not lay out again, so show it anew.
                showItemDetail(for: .preview(key: controller.key), libraryId: controller.libraryId, scrolledToKey: nil, animated: false)
            }
        } else if let controller = mainController.inspectedItemDetailController {
            // Item info beside the list goes over it, as it was shown. Not when the person had hidden the pane.
            mainController.clearInspector()
            guard !Defaults.shared.itemPaneHidden || controller.isEditingItem else { return }
            if controller.isEditingItem {
                navigationController.pushViewController(controller, animated: false)
            } else {
                showItemDetail(for: .preview(key: controller.key), libraryId: controller.libraryId, scrolledToKey: nil, animated: false)
            }
        }
    }

    /// The item pane is about to show: it shows the item selected in the list while it was hidden.
    func itemPaneWillShow() {
        guard let mainController else { return }
        let selectedKey = itemsViewController?.itemPaneKey
        guard selectedKey != mainController.inspectedItemDetailController?.key else { return }
        if let selectedKey {
            showItemDetail(for: .preview(key: selectedKey), libraryId: libraryId, scrolledToKey: nil, animated: false)
        } else {
            mainController.clearInspector()
        }
    }

    /// Removes the item info, whether it's beside the items or over them.
    private func hideItemDetail(_ controller: ItemDetailViewController?) {
        if let controller, let mainController, mainController.inspectedItemDetailController === controller {
            mainController.clearInspector()
            itemsViewController?.inspectorDidShow(itemKey: nil)
            return
        }
        navigationController?.popViewController(animated: true)
    }

    func showCollectionsPicker(in library: Library, cancelled: @escaping () -> Void, completed: @escaping (Set<String>) -> Void) {
        guard let dbStorage = controllers.userControllers?.dbStorage else {
            cancelled()
            return
        }

        DDLogInfo("DetailCoordinator: show collection picker")

        let state = CollectionsPickerState(library: library, excludedKeys: [], selected: [])
        let handler = CollectionsPickerActionHandler(dbStorage: dbStorage)
        let viewModel = ViewModel(initialState: state, handler: handler)
        let controller = CollectionsPickerViewController(mode: .multiple(selected: completed, cancelled: cancelled), viewModel: viewModel)

        let navigationController = UINavigationController(rootViewController: controller)
        navigationController.isModalInPresentation = true
        navigationController.modalPresentationStyle = .formSheet
        guard let presenter = self.navigationController else {
            cancelled()
            return
        }
        presenter.present(navigationController, animated: true, completion: nil)
    }

    func showDeletionQuestion(count: Int, confirmAction: @escaping () -> Void, cancelAction: @escaping () -> Void) {
        let question = L10n.Items.deleteQuestion(count)
        self.ask(question: question, title: L10n.delete, isDestructive: true, confirm: confirmAction, cancel: cancelAction)
    }

    func showRemoveFromCollectionQuestion(count: Int, cancelAction: @escaping () -> Void, confirmAction: @escaping () -> Void) {
        let question = L10n.Items.removeFromCollectionQuestion(count)
        ask(question: question, title: L10n.Items.removeFromCollectionTitle, isDestructive: false, confirm: confirmAction, cancel: cancelAction)
    }

    private func ask(question: String, title: String, isDestructive: Bool, confirm: @escaping () -> Void, cancel: (() -> Void)? = nil) {
        guard let navigationController else {
            cancel?()
            return
        }
        let controller = UIAlertController(title: title, message: question, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.yes, style: (isDestructive ? .destructive : .default), handler: { _ in
            confirm()
        }))
        controller.addAction(UIAlertAction(title: L10n.no, style: .cancel, handler: { _ in
            cancel?()
        }))
        navigationController.present(controller, animated: true, completion: nil)
    }

    /// Opens the citation composer with the given items, to copy their citation.
    /// - parameter locator: Page to cite each item at, e.g. the page a reader shows.
    /// - parameter annotationsSource: The document whose annotations the composer can quote, when it's opened from a reader.
    func showCitation(
        using presenter: UIViewController?,
        for itemIds: [String],
        libraryId: LibraryIdentifier,
        locator: String?,
        annotationsSource: CitationComposerState.AnnotationsSource?,
        delegate: DetailCitationCoordinatorDelegate?
    ) {
        DDLogInfo("DetailCoordinator: show citation composer for \(itemIds)")
        let sources = itemIds.map({ CitationController.CitedItem(key: $0, locator: locator ?? "") })
        guard let controller = citationComposer(sources: sources, libraryId: libraryId, mode: .copy, suggestedKeys: itemIds, annotationsSource: annotationsSource) else { return }
        controller.coordinatorDelegate = delegate ?? self
        presentCitationComposer(controller, using: presenter)
    }

    /// Opens the citation composer for the note editor, which inserts the citation it gives, or replaces the one being edited.
    func showCitationComposer(
        using presenter: UIViewController,
        sources: [CitationController.CitedItem],
        libraryId: LibraryIdentifier,
        suggestedKeys: [String],
        inserted: @escaping (CitationComposerState.Insertion) -> Void,
        cancelled: @escaping () -> Void
    ) {
        DDLogInfo("DetailCoordinator: show citation composer for a note")
        guard let controller = citationComposer(sources: sources, libraryId: libraryId, mode: .insert, suggestedKeys: suggestedKeys, annotationsSource: nil) else {
            cancelled()
            return
        }
        controller.coordinatorDelegate = self
        controller.inserted = inserted
        controller.cancelled = cancelled
        presentCitationComposer(controller, using: presenter)
    }

    private func citationComposer(
        sources: [CitationController.CitedItem],
        libraryId: LibraryIdentifier,
        mode: CitationComposerState.Mode,
        suggestedKeys: [String],
        annotationsSource: CitationComposerState.AnnotationsSource?
    ) -> CitationComposerViewController? {
        guard let citationController = controllers.userControllers?.citationController, let dbStorage = controllers.userControllers?.dbStorage else { return nil }
        let state = CitationComposerState(
            sources: sources,
            libraryId: libraryId,
            styleId: Defaults.shared.quickCopyStyleId,
            localeId: Defaults.shared.quickCopyLocaleId,
            exportAsHtml: Defaults.shared.quickCopyAsHtml,
            mode: mode,
            suggestedKeys: suggestedKeys,
            annotationsSource: annotationsSource
        )
        let handler = CitationComposerActionHandler(citationController: citationController, dbStorage: dbStorage)
        return CitationComposerViewController(viewModel: ViewModel(initialState: state, handler: handler))
    }

    private func presentCitationComposer(_ controller: CitationComposerViewController, using presenter: UIViewController?) {
        guard let resolvedPresenter = presenter ?? navigationController else { return }
        let navigationController = UINavigationController(rootViewController: controller)
        // A form sheet in a regular width, a sheet which can grow to full height in a compact one
        navigationController.modalPresentationStyle = .formSheet
        if (resolvedPresenter.view.window ?? resolvedPresenter.view).traitCollection.horizontalSizeClass == .compact, let sheet = navigationController.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        resolvedPresenter.present(navigationController, animated: true, completion: nil)
    }

    func copyBibliography(using presenter: UIViewController, for itemIds: [String], libraryId: LibraryIdentifier, delegate: DetailCopyBibliographyCoordinatorDelegate?) {
        DDLogInfo("DetailCoordinator: copy bibliography for \(itemIds)")
        if QuickCopyFormat.exportFormatLabel != nil, let exportController = controllers.userControllers?.exportController {
            copy(exportController.copyInQuickCopyFormat(keys: itemIds, libraryId: libraryId), using: presenter, message: L10n.Export.copied)
            return
        }
        quickCopy(.bibliography, using: presenter, for: itemIds, libraryId: libraryId, delegate: delegate) { [weak presenter] in
            guard let window = presenter?.view.window else { return }
            CopyConfirmationBanner.show(in: window, message: L10n.Citation.bibliographyCopied)
        }
    }

    /// Copies the Quick Copy citation straight away, like desktop's ⇧⌘A, then offers to add a page in the citation sheet.
    func copyCitation(using presenter: UIViewController, for itemIds: [String], libraryId: LibraryIdentifier) {
        copyCitation(using: presenter, for: itemIds, libraryId: libraryId, delegate: nil)
    }

    /// - parameter delegate: Handles a missing style and errors of the citation sheet, e.g. a reader which presents them itself.
    func copyCitation(
        using presenter: UIViewController,
        for itemIds: [String],
        libraryId: LibraryIdentifier,
        delegate: (DetailCopyBibliographyCoordinatorDelegate & DetailCitationCoordinatorDelegate)?
    ) {
        DDLogInfo("DetailCoordinator: copy citation for \(itemIds)")
        quickCopy(.citation, using: presenter, for: itemIds, libraryId: libraryId, delegate: delegate) { [weak self, weak presenter, weak delegate] in
            guard let presenter, let window = presenter.view.window else { return }
            CopyConfirmationBanner.show(in: window, message: L10n.Citation.citationCopied, actionTitle: L10n.Citation.addPage) { [weak self, weak presenter, weak delegate] in
                self?.showCitation(using: presenter, for: itemIds, libraryId: libraryId, locator: nil, annotationsSource: nil, delegate: delegate)
            }
        }
    }

    /// Copies text selected in a reader in quotation marks, followed by the Quick Copy citation of its item at the page it's on.
    func copyQuotation(
        using presenter: UIViewController,
        text: String,
        pageLabel: String?,
        for itemId: String,
        libraryId: LibraryIdentifier,
        delegate: DetailCopyBibliographyCoordinatorDelegate?
    ) {
        DDLogInfo("DetailCoordinator: copy quotation for \(itemId)")
        quickCopy(.quotation(text: text, pageLabel: pageLabel), using: presenter, for: [itemId], libraryId: libraryId, delegate: delegate) { [weak presenter] in
            guard let window = presenter?.view.window else { return }
            CopyConfirmationBanner.show(in: window, message: L10n.Citation.quotationCopied)
        }
    }

    private func quickCopy(
        _ kind: CopyBibliographyState.Kind,
        using presenter: UIViewController,
        for itemIds: [String],
        libraryId: LibraryIdentifier,
        delegate: DetailCopyBibliographyCoordinatorDelegate?,
        copied: @escaping () -> Void
    ) {
        guard let citationController = controllers.userControllers?.citationController else { return }

        let state = CopyBibliographyState(
            kind: kind,
            itemIds: itemIds,
            libraryId: libraryId,
            styleId: Defaults.shared.quickCopyStyleId,
            localeId: Defaults.shared.quickCopyLocaleId,
            exportAsHtml: Defaults.shared.quickCopyAsHtml
        )
        let handler = CopyBibliographyActionHandler(citationController: citationController)
        let viewModel = ViewModel(initialState: state, handler: handler)
        let controller = CopyBibliographyViewController(viewModel: viewModel)
        controller.coordinatorDelegate = delegate ?? self
        controller.copied = copied

        controller.modalPresentationStyle = .overCurrentContext
        controller.modalTransitionStyle = .crossDissolve
        presenter.present(controller, animated: true)
    }

    /// Desktop's Generate Report from Items…: the HTML report of the items, with Share and Print.
    func showReport(using presenter: UIViewController?, for itemIds: [String], libraryId: LibraryIdentifier) {
        DDLogInfo("DetailCoordinator: show report for \(itemIds)")
        guard let presenter = presenter ?? navigationController else { return }
        ReportViewController.present(from: presenter, scope: .items(keys: itemIds, libraryId: libraryId), name: nil, controllers: controllers)
    }

    /// Desktop's File ▸ Export Items…: the Export sheet for the items. A single note is exported under its title.
    func showExport(using presenter: UIViewController?, for itemIds: [String], libraryId: LibraryIdentifier) {
        DDLogInfo("DetailCoordinator: show export for \(itemIds)")
        guard let presenter = presenter ?? navigationController else { return }
        var name: String?
        if itemIds.count == 1,
           let item = try? controllers.userControllers?.dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: itemIds[0]), on: .main),
           item.rawType == ItemTypes.note {
            let title = item.displayTitle.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? ""
            name = title.isEmpty ? nil : String(title.replacingOccurrences(of: "[/\\\\?%*:|\"<>]", with: "", options: .regularExpression).prefix(120))
        }
        ExportCoordinator.present(from: presenter, scope: .items(keys: itemIds, libraryId: libraryId), name: name, controllers: controllers, parent: self)
    }

    /// The items list's Share: the share sheet with the Quick Copy bibliography, and Create Bibliography…, Generate Report… and Export… for other formats.
    func showShare(using presenter: UIViewController, button: UIBarButtonItem?, for itemIds: [String], libraryId: LibraryIdentifier) {
        DDLogInfo("DetailCoordinator: show share for \(itemIds)")
        guard let citationController = controllers.userControllers?.citationController else { return }
        ItemsShareSheet.present(
            from: presenter,
            button: button,
            itemIds: itemIds,
            libraryId: libraryId,
            citationController: citationController,
            createBibliography: { [weak self, weak presenter] in
                guard let self, let presenter else { return }
                showCiteExport(using: presenter, for: itemIds, libraryId: libraryId)
            },
            generateReport: { [weak self, weak presenter] in
                guard let self, let presenter else { return }
                showReport(using: presenter, for: itemIds, libraryId: libraryId)
            },
            export: { [weak self, weak presenter] in
                self?.showExport(using: presenter, for: itemIds, libraryId: libraryId)
            }
        )
    }

    /// Copies notes in the note Quick Copy format, Markdown + Rich Text by default, as desktop's ⇧⌘C does for notes.
    func copyNotes(using presenter: UIViewController, for itemIds: [String], libraryId: LibraryIdentifier) {
        DDLogInfo("DetailCoordinator: copy notes \(itemIds)")
        guard let exportController = controllers.userControllers?.exportController else { return }
        copy(exportController.copyNotes(keys: itemIds, libraryId: libraryId), using: presenter, message: itemIds.count == 1 ? L10n.Export.noteCopied : L10n.Export.notesCopied)
    }

    private func copy(_ copying: Single<Void>, using presenter: UIViewController, message: String) {
        _ = copying.subscribe(onSuccess: { [weak presenter] in
            guard let window = presenter?.view.window else { return }
            CopyConfirmationBanner.show(in: window, message: message)
        }, onFailure: { [weak presenter] error in
            DDLogError("DetailCoordinator: can't copy - \(error)")
            let controller = UIAlertController(title: L10n.error, message: L10n.Errors.Export.failed, preferredStyle: .alert)
            controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel))
            presenter?.present(controller, animated: true)
        })
    }

    func showCiteExport(for itemIds: [String], libraryId: LibraryIdentifier) {
        DDLogInfo("DetailCoordinator: show citation/bibliography export for \(itemIds)")

        guard let presenter = navigationController else { return }
        showCiteExport(using: presenter, for: itemIds, libraryId: libraryId)
    }

    func showCiteExport(using presenter: UIViewController, for itemIds: [String], libraryId: LibraryIdentifier) {
        CitationBibliographyExportCoordinator.present(from: presenter, itemIds: itemIds, libraryId: libraryId, title: nil, controllers: controllers, parent: self)
    }

    func showFilters(filters: [ItemsFilter], filtersDelegate: BaseItemsViewController, button: UIBarButtonItem) {
        DDLogInfo("DetailCoordinator: show item filters")

        let navigationController = NavigationViewController()
        if self.navigationController?.traitCollection.horizontalSizeClass == .compact {
            // A popover would be shown as a sheet too, but changing it to a popover while it's being presented (e.g. when an iPhone Duo is unfolded)
            // leaves it on screen without a presenter
            navigationController.modalPresentationStyle = .pageSheet
            navigationController.useHalfHeightSheet()
        } else {
            navigationController.modalPresentationStyle = .popover
            navigationController.popoverPresentationController?.sourceItem = button
        }

        let coordinator = ItemsFilterCoordinator(
            filters: filters,
            filtersDelegate: filtersDelegate,
            navigationController: navigationController,
            mainCoordinatorDelegate: mainCoordinatorDelegate,
            controllers: controllers
        )
        coordinator.parentCoordinator = self
        childCoordinators.append(coordinator)
        coordinator.start(animated: false)

        self.navigationController?.present(navigationController, animated: true, completion: nil)
    }

    func dismissFilters() {
        guard let coordinator = childCoordinators.first(where: { $0 is ItemsFilterCoordinator }) as? ItemsFilterCoordinator,
              let navigationController = coordinator.navigationController
        else { return }
        // A dismissal while it's still being presented leaves it on screen, it dismisses itself when it has appeared
        guard !navigationController.isBeingPresented && navigationController.transitionCoordinator == nil else { return }
        navigationController.dismiss(animated: true)
    }

    func show(error: ItemsError) {
        let message: String
        switch error {
        case .dataLoading:
            message = L10n.Errors.Items.loading

        case .deletion:
            message = L10n.Errors.Items.deletion

        case .deletionFromCollection, .deletionFromRecentlyRead:
            message = L10n.Errors.Items.deletionFromCollection

        case .collectionAssignment:
            message = L10n.Errors.Items.addToCollection

        case .itemMove:
            message = L10n.Errors.Items.moveItem

        case .noteSaving:
            message = L10n.Errors.Items.saveNote

        case .attachmentAdding(let type):
            switch type {
            case .couldNotSave:
                message = L10n.Errors.Items.addAttachment

            case .someFailed(let failed):
                message = L10n.Errors.Items.addSomeAttachments(failed.joined(separator: ","))
            }

        case .duplicationLoading:
            message = L10n.Errors.Items.loadDuplication
        }

        let controller = UIAlertController(title: L10n.error, message: message, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel, handler: nil))
        self.navigationController?.present(controller, animated: true, completion: nil)
    }

    private func showLookup(startWith: LookupStartingView) {
        let navigationController = NavigationViewController()
        navigationController.isModalInPresentation = true
        navigationController.modalPresentationStyle = .formSheet

        let coordinator = LookupCoordinator(startWith: startWith, navigationController: navigationController, controllers: self.controllers)
        coordinator.parentCoordinator = self
        self.childCoordinators.append(coordinator)
        coordinator.start(animated: false)

        self.navigationController?.present(navigationController, animated: true, completion: nil)
    }
    
    func showLookup() {
        showLookup(startWith: .manual(restoreLookupState: true))
    }

    func showAdvancedSearch(search: AdvancedSearch?, library: Library, collection: Collection, apply: @escaping (AdvancedSearch?) -> Void) {
        guard let dbStorage = controllers.userControllers?.dbStorage, let navigationController else { return }
        DDLogInfo("DetailCoordinator: show advanced search")

        let options: ReadAdvancedSearchOptionsDbRequest.Response
        do {
            options = try dbStorage.perform(request: ReadAdvancedSearchOptionsDbRequest(libraryId: library.identifier), on: .main)
        } catch let error {
            DDLogError("DetailCoordinator: can't read advanced search options - \(error)")
            return
        }

        // As on desktop, a search can be saved in the library or in a collection or saved search, which then limits it
        let canSave: Bool
        switch collection.identifier {
        case .collection, .search, .custom(.all):
            canSave = library.metadataEditable

        case .custom:
            canSave = false
        }
        let untitled = L10n.AdvancedSearch.untitled
        var defaultSaveName = untitled
        var number = 2
        while options.savedSearchNames.contains(defaultSaveName) {
            defaultSaveName = "\(untitled) \(number)"
            number += 1
        }

        let model = AdvancedSearchModel(
            search: search,
            canSave: canSave,
            defaultSaveName: defaultSaveName,
            schemaController: controllers.schemaController,
            collections: options.collections,
            savedSearches: options.savedSearches,
            users: options.users
        )
        let controller = UINavigationController(rootViewController: UIHostingController(rootView: AdvancedSearchView(model: model)))
        controller.modalPresentationStyle = .formSheet
        controller.isModalInPresentation = true

        model.onCancel = { [weak controller] in
            controller?.dismiss(animated: true)
        }
        model.onClear = {
            apply(nil)
        }
        model.onSearch = { [weak controller] search in
            apply(search)
            controller?.dismiss(animated: true)
        }
        model.onSave = { [weak controller] name, search in
            let saved = search.scoped(to: collection.identifier, includeSubcollections: Defaults.shared.showSubcollectionItems)
            let request = CreateSearchDbRequest(key: KeyGenerator.newKey, name: name, conditions: saved.conditions, libraryId: library.identifier)
            do {
                try dbStorage.perform(request: request, on: .main)
            } catch let error {
                DDLogError("DetailCoordinator: can't save search - \(error)")
                let alert = UIAlertController(title: L10n.error, message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: L10n.ok, style: .cancel))
                controller?.present(alert, animated: true)
                return
            }
            apply(search)
            controller?.dismiss(animated: true)
        }

        navigationController.present(controller, animated: true)
    }
}

extension DetailCoordinator: DetailItemDetailCoordinatorDelegate {
    func showAttachmentPicker(save: @escaping ([URL]) -> Void) {
        guard let navigationController else { return }
        let controller = DocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        controller.popoverPresentationController?.sourceItem = navigationController.visibleViewController?.view
        controller.observable
                  .observe(on: MainScheduler.instance)
                  .subscribe(onNext: { urls in
                      save(urls)
                  })
                  .disposed(by: self.disposeBag)
        navigationController.present(controller, animated: true, completion: nil)
    }

    func showAttachmentError(_ error: Error) {
        let (message, actions) = attachmentMessageAndActions(for: error)
        let controller = UIAlertController(title: L10n.error, message: message, preferredStyle: .alert)
        for action in actions {
            controller.addAction(action)
        }
        navigationController?.present(controller, animated: true, completion: nil)

        func attachmentMessageAndActions(for error: Error) -> (String, [UIAlertAction]) {
            let cancelAction: [UIAlertAction] = [UIAlertAction(title: L10n.ok, style: .cancel)]
            if let error = error as? AttachmentDownloader.Error {
                switch error {
                case .incompatibleAttachment:
                    return (L10n.Errors.Attachments.incompatibleAttachment, cancelAction)

                case .zipDidntContainRequestedFile:
                    return (L10n.Errors.Attachments.cantOpenAttachment, cancelAction)

                case .cantUnzipSnapshot:
                    return (L10n.Errors.Attachments.cantUnzipSnapshot, cancelAction)

                case .invalidZipDownload:
                    return (L10n.Errors.Attachments.invalidWebdavZipDownload, cancelAction)

                case .cancelled:
                    break
                }
            }

            if let afError = error as? AFError, let result = afErrorMessageAndActions(from: afError, url: nil, cancelAction: cancelAction) {
                return result
            }

            if let responseError = error as? AFResponseError, let result = afErrorMessageAndActions(from: responseError.error, url: responseError.url, cancelAction: cancelAction) {
                return result
            }

            return (L10n.Errors.Attachments.cantOpenAttachment, cancelAction)
        }

        func afErrorMessageAndActions(from error: AFError, url: URL?, cancelAction: [UIAlertAction]) -> (String, [UIAlertAction])? {
            switch error {
            case .responseValidationFailed(let reason):
                switch reason {
                case .unacceptableStatusCode(let code):
                    let webDavEnabled = controllers.userControllers?.webDavController.sessionStorage.isEnabled ?? false
                    switch code {
                    case 401:
                        if webDavEnabled {
                            let action = UIAlertAction(title: L10n.goToSettings, style: .default) { [weak self] _ in
                                guard let self, let navigationController else { return }
                                showSettings(using: navigationController, initialScreen: .sync)
                            }
                            return(L10n.Errors.Attachments.unauthorizedWebdav, [action] + cancelAction)
                        }

                    case 403:
                        if webDavEnabled {
                            let message = L10n.Errors.Attachments.forbiddenWebdav(url?.lastPathComponent ?? L10n.Errors.Attachments.genericFilename)
                            return(message, cancelAction)
                        }

                    case 404:
                        let messageStart: String
                        if webDavEnabled {
                            messageStart = L10n.Errors.Attachments.missingWebdav
                        } else {
                            messageStart = L10n.Errors.Attachments.missingZotero
                        }

                        let message = "\(messageStart) \(L10n.Errors.Attachments.missingAdditional)"
                        let action = UIAlertAction(title: L10n.moreInformation, style: .default) { [weak self] _ in
                            self?.showWeb(url: URL(string: "https://www.zotero.org/support/kb/files_not_syncing")!)
                        }
                        return (message, cancelAction + [action])

                    case 429:
                        let message = webDavEnabled ? L10n.Errors.Attachments.tooManyRequestsWebdav : L10n.Errors.Attachments.tooManyRequests
                        return (message, cancelAction)

                    default:
                        break
                    }

                default:
                    break
                }

            default:
                break
            }
            return nil
        }
    }

    func showCreatorCreation(for itemType: String, saved: @escaping CreatorEditSaveAction) {
        guard let schema = self.controllers.schemaController.creators(for: itemType)?.first(where: { $0.primary }),
              let localized = self.controllers.schemaController.localized(creator: schema.creatorType) else { return }
        let creator = ItemDetailState.Creator(type: schema.creatorType, primary: schema.primary, localizedType: localized, namePresentation: Defaults.shared.creatorNamePresentation)
        self._showCreatorEditor(for: creator, itemType: itemType, saved: saved, deleted: nil)
    }

    func showCreatorEditor(for creator: ItemDetailState.Creator, itemType: String, saved: @escaping CreatorEditSaveAction, deleted: @escaping CreatorEditDeleteAction) {
        self._showCreatorEditor(for: creator, itemType: itemType, saved: saved, deleted: deleted)
    }

    private func _showCreatorEditor(for creator: ItemDetailState.Creator, itemType: String, saved: @escaping CreatorEditSaveAction, deleted: CreatorEditDeleteAction?) {
        DDLogInfo("DetailCoordinator: show item detail creator editor for \(creator.type)")

        let navigationController = NavigationViewController()
        navigationController.isModalInPresentation = true
        navigationController.modalPresentationStyle = .formSheet

        let coordinator = CreatorEditCoordinator(creator: creator, itemType: itemType, saved: saved, deleted: deleted, navigationController: navigationController, controllers: self.controllers)
        coordinator.parentCoordinator = self
        self.childCoordinators.append(coordinator)
        coordinator.start(animated: false)

        self.navigationController?.present(navigationController, animated: true, completion: nil)
    }

    func showTypePicker(selected: String, picked: @escaping (String) -> Void) {
        DDLogInfo("DetailCoordinator: show item type picker")
        let viewModel = ItemTypePickerViewModelCreator.create(selected: selected, schemaController: self.controllers.schemaController)
        self.presentPicker(viewModel: viewModel, requiresSaveButton: false, saveAction: picked)
    }

    private func presentPicker(viewModel: ViewModel<SinglePickerActionHandler>, requiresSaveButton: Bool, saveAction: @escaping (String) -> Void) {
        let view = SinglePickerView(requiresSaveButton: requiresSaveButton, requiresCancelButton: true, saveAction: saveAction) { [weak self] completion in
            self?.navigationController?.dismiss(animated: true, completion: {
                completion?()
            })
        }
        .environmentObject(viewModel)

        let controller = UINavigationController(rootViewController: UIHostingController(rootView: view))
        controller.isModalInPresentation = true
        controller.modalPresentationStyle = .formSheet
        self.navigationController?.present(controller, animated: true, completion: nil)
    }

    func showDeletedAlertForItem(key: String, completion: @escaping (Bool) -> Void) {
        let popAction: () -> Void = { [weak self] in
            guard let self, let navigationController else { return }
            let hide: () -> Void = { [weak self] in
                guard let self else { return }
                hideItemDetail(itemDetailController(forKey: key))
            }
            if navigationController.presentedViewController != nil {
                navigationController.dismiss(animated: true, completion: hide)
            } else {
                hide()
            }
        }

        let controller = UIAlertController(title: L10n.ItemDetail.deletedTitle, message: L10n.ItemDetail.deletedMessage, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.yes, style: .default, handler: { _ in
            completion(false)
        }))
        controller.addAction(UIAlertAction(title: L10n.delete, style: .destructive, handler: { _ in
            completion(true)
            popAction()
        }))
        self.navigationController?.present(controller, animated: true, completion: nil)
    }

    func show(error: ItemDetailError, viewModel: ViewModel<ItemDetailActionHandler>) {
        let title: String
        let message: String
        var actions: [UIAlertAction] = []
        
        switch error {
        case .droppedFields(let fields):
            title = L10n.Errors.ItemDetail.droppedFieldsTitle
            message = self.droppedFieldsMessage(for: fields)
            actions.append(UIAlertAction(title: L10n.ok, style: .default, handler: { [weak viewModel] _ in
                viewModel?.process(action: .acceptPrompt)
            }))
            actions.append(UIAlertAction(title: L10n.cancel, style: .cancel, handler: { [weak viewModel] _ in
                viewModel?.process(action: .cancelPrompt)
            }))

        case .cantCreateData:
            title = L10n.error
            message = L10n.Errors.ItemDetail.cantLoadData
            actions.append(UIAlertAction(title: L10n.ok, style: .cancel, handler: { [weak self, weak viewModel] _ in
                guard let self else { return }
                hideItemDetail(viewModel.flatMap({ self.itemDetailController(forKey: $0.state.key) }))
            }))

        case .cantAddAttachments(let error):
            switch error {
            case .someFailedCreation(let names), .couldNotMoveFromSource(let names):
                title = L10n.error
                message = L10n.Errors.ItemDetail.cantCreateAttachmentsWithNames(names.joined(separator: ", "))

            case .allFailedCreation:
                title = L10n.error
                message = L10n.Errors.ItemDetail.cantCreateAttachments
            }

        case .cantSaveNote:
            title = L10n.error
            message = L10n.Errors.ItemDetail.cantSaveNote

        case .cantStoreChanges:
            title = L10n.error
            message = L10n.Errors.ItemDetail.cantSaveChanges

        case .cantTrashItem:
            title = L10n.error
            message = L10n.Errors.ItemDetail.cantTrashItem

        case .typeNotSupported(let type):
            title = L10n.error
            message = L10n.Errors.ItemDetail.unsupportedType(type)

        case .cantSaveTags:
            title = L10n.error
            message = L10n.Errors.ItemDetail.cantSaveTags

        case .cantRemoveItem, .cantRemoveParent:
            title = L10n.error
            message = L10n.Errors.unknown
            
        case .cantRemoveCollection:
            title = L10n.error
            message = L10n.Errors.Items.deletionFromCollection
        }

        let controller = UIAlertController(title: title, message: message, preferredStyle: .alert)
        actions.forEach({ controller.addAction($0) })
        self.navigationController?.present(controller, animated: true, completion: nil)
    }

    /// Message for `ItemDetailError.droppedFields` error.
    /// - parameter names: Names of fields with values that will disappear if type will change.
    /// - returns: Error message.
    private func droppedFieldsMessage(for names: [String]) -> String {
        let formattedNames = names.map({ "- \($0)\n" }).joined()
        return L10n.Errors.ItemDetail.droppedFieldsMessage(formattedNames)
    }

    func hide(itemDetail controller: ItemDetailViewController) {
        hideItemDetail(controller)
    }

    /// The item info of the item, beside or over the items.
    private func itemDetailController(forKey key: String) -> ItemDetailViewController? {
        if let controller = mainController?.inspectedItemDetailController, controller.key == key {
            return controller
        }
        return navigationController?.viewControllers.compactMap({ $0 as? ItemDetailViewController }).last(where: { $0.key == key })
    }

    func showDataReloaded(completion: @escaping () -> Void) {
        let controller = UIAlertController(title: L10n.warning, message: L10n.ItemDetail.dataReloaded, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel, handler: { _ in
            completion()
        }))
        self.navigationController?.present(controller, animated: true, completion: nil)
    }

    func show(collection: Collection, libraryId: LibraryIdentifier) {
        (navigationController?.splitViewController as? MainViewController)?.masterCoordinator?.showCollections(for: libraryId, preselectedCollection: collection.identifier, animated: true)
    }
    
    func show(library: LibraryIdentifier) {
        (navigationController?.splitViewController as? MainViewController)?.masterCoordinator?.showCollections(for: libraryId, preselectedCollection: .custom(.all), animated: true)
    }
}

extension DetailCoordinator: DetailNoteEditorCoordinatorDelegate {
    func showNote(
        library: Library,
        kind: NoteEditorKind,
        text: String = "",
        tags: [Tag] = [],
        parentTitleData: NoteEditorState.TitleData? = nil,
        title: String? = nil,
        saveCallback: ((Note) -> Void)?
    ) {
        guard let navigationController else { return }
        switch kind {
        case .itemCreation, .standaloneCreation:
            DDLogInfo("DetailCoordinator: show note creation")

        case .edit(let key), .readOnly(let key):
            DDLogInfo("DetailCoordinator: show note \(key)")
        }
        let (controller, viewModel) = createNoteController(library: library, kind: kind, text: text, tags: tags, parentTitleData: parentTitleData, title: title)
        navigationController.present(controller, animated: true)

        if let saveCallback {
            viewModel.stateObservable
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { state in
                    guard state.changes.contains(.saved), case .edit(let key) = state.kind else { return }
                    saveCallback(Note(key: key, text: state.text, tags: state.tags))
                })
                .disposed(by: disposeBag)
        }
    }
}

extension DetailCoordinator: DetailMissingStyleErrorDelegate {
    func showMissingStyleError(using presenter: UINavigationController?) {
        guard let resolvedPresenter = presenter ?? navigationController else { return }
        let controller = UIAlertController(title: L10n.error, message: L10n.Errors.Citation.missingStyle, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel, handler: nil))
        controller.addAction(UIAlertAction(title: L10n.Errors.Citation.openSettings, style: .default, handler: { [weak self] _ in
            self?.showSettings(using: resolvedPresenter, initialScreen: .export)
        }))

        if resolvedPresenter.presentedViewController == nil {
            resolvedPresenter.present(controller, animated: true)
        } else {
            resolvedPresenter.dismiss(animated: true) {
                resolvedPresenter.present(controller, animated: true)
            }
        }
    }
}

extension DetailCoordinator: DetailCitationCoordinatorDelegate {
    func showCitationPreviewError(using presenter: UINavigationController, errorMessage: String) {
        let controller = UIAlertController(title: L10n.error, message: errorMessage, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel, handler: nil))
        presenter.present(controller, animated: true, completion: nil)
    }
}

extension DetailCoordinator: DetailCopyBibliographyCoordinatorDelegate { }

// swiftlint:disable private_over_fileprivate
fileprivate class AVPlayerDelegate: NSObject, AVPlayerViewControllerDelegate {
    private var dismissBlock: () -> Void

    init(dismissBlock: @escaping () -> Void) {
        self.dismissBlock = dismissBlock
        super.init()
    }

    func playerViewController(_ playerViewController: AVPlayerViewController, willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
        dismissBlock()
    }
}
// swiftlint:enable private_over_fileprivate
