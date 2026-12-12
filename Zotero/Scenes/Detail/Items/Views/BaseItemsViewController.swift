//
//  BaseItemsViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 17/10/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import SwiftUI
import UIKit

import CocoaLumberjackSwift
import RealmSwift
import RxSwift
import WebKit
import ZIPFoundation

class BaseItemsViewController: UIViewController {
    enum RightBarButtonItem: Int {
        case select
        case done
        case selectAll
        case deselectAll
        case add
        case emptyTrash
        case itemPane
    }

    private static let itemBatchingLimit = 150
    unowned let controllers: Controllers
    let disposeBag: DisposeBag

    weak var collectionView: UICollectionView!
    var toolbarController: ItemsToolbarController?
    var refreshController: SyncRefreshController?
    var handler: ItemsCollectionViewHandler?
    weak var tagFilterDelegate: ItemsTagFilterDelegate?
    weak var coordinatorDelegate: (DetailItemsCoordinatorDelegate & DetailNoteEditorCoordinatorDelegate)?
    private let debugReaderQueue: DispatchQueue?
    private var readerURL: URL?

    init(controllers: Controllers, coordinatorDelegate: (DetailItemsCoordinatorDelegate & DetailNoteEditorCoordinatorDelegate)) {
        self.controllers = controllers
        self.coordinatorDelegate = coordinatorDelegate
        disposeBag = DisposeBag()
        #if DEBUG
        debugReaderQueue = DispatchQueue(label: "org.zotero.DebugReaderQueue", qos: .userInteractive)
        #else
        debugReaderQueue = nil
        #endif
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (self: BaseItemsViewController, previousTraitCollection: UITraitCollection) in
                self.sizeClassesDidChange(previousTraitCollection: previousTraitCollection)
            }
        }
        createCollectionView()
        if #available(iOS 26.0.0, *) {
            // The items continue below the toolbar, whose items float above them (Liquid Glass), but end above the keyboard
            view.keyboardLayoutGuide.usesBottomSafeArea = false
        } else {
            navigationController?.toolbar.barTintColor = UIColor.systemBackground
        }
        setupTitle()
        setupSearchBar()
        if let scheduler = controllers.userControllers?.syncScheduler {
            refreshController = SyncRefreshController(libraryId: library.identifier, view: collectionView, syncScheduler: scheduler)
        }
        startObservingSyncProgress()

        func createCollectionView() {
            // The handler gives it its list layout.
            let collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
            collectionView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(collectionView)

            // Between the sidebar and the item pane, which float over the column: under them, the selected row would show through.
            NSLayoutConstraint.activate([
                collectionView.topAnchor.constraint(equalTo: view.topAnchor),
                collectionView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                collectionView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
                collectionView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
            ])

            self.collectionView = collectionView
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if #available(iOS 18, *) {
            // In some cases in iOS 18, where the horizontal size class changes, e.g. when switching to a scene with a PDF reader and dismissing it,
            // this error is logged multiple times, and leaves the search bar in stack placement, but overlapping the table view:
            // "UINavigationBar has changed horizontal size class without updating search bar to new placement. Fixing, but delegate searchBarPlacement callbacks have been skipped."
            // Setting "navigationItem.preferredSearchBarPlacement = .inline" explicitly, would even freeze the app and crash it.
            // Instead, hiding and showing the navigation bar momentarily when the view will appear, fixes the issue.
            navigationController?.setNavigationBarHidden(true, animated: false)
            navigationController?.setNavigationBarHidden(false, animated: false)
        }
        toolbarController?.willAppear()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // From iOS 17 the trait change registration in `viewDidLoad()` handles this.
        if #available(iOS 17.0, *) { return }
        sizeClassesDidChange(previousTraitCollection: previousTraitCollection)
    }

    private func sizeClassesDidChange(previousTraitCollection: UITraitCollection?) {
        // willTransition(to:with:) seems to not be not called for all transitions, so instead a trait change is used w/ a short animation block.
        guard traitCollection.horizontalSizeClass != previousTraitCollection?.horizontalSizeClass ||
              traitCollection.showsTagFilterInSidebar != previousTraitCollection?.showsTagFilterInSidebar
        else { return }
        if traitCollection.showsTagFilterInSidebar != previousTraitCollection?.showsTagFilterInSidebar {
            // The filters popup is laid out for the layout it was opened in, and the sidebar may show the tag filter now
            coordinatorDelegate?.dismissFilters()
        }
        setupTitle()
        updateSearchBarPlacement()
        UIView.animate(withDuration: 0.1) {
            self.toolbarController?.reloadToolbarItems(for: self.toolbarData)
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let key = presses.first?.key, key.characters == "f", key.modifierFlags.contains(.command) else {
            super.pressesBegan(presses, with: event)
            return
        }
        navigationItem.searchController?.searchBar.becomeFirstResponder()
    }

    // MARK: - Actions

    func updateTagFilter(filters: [ItemsFilter], collectionId: CollectionIdentifier, libraryId: LibraryIdentifier) {
        tagFilterDelegate?.itemsDidChange(filters: filters, collectionId: collection.identifier, libraryId: library.identifier)
    }

    func showDocumentWorkerRecorder(button: UIBarButtonItem) {
        guard let documentWorkerController = controllers.userControllers?.documentWorkerController,
              let recorder = documentWorkerController.recorder
        else { return }
        let controller = UIHostingController(
            rootView: DocumentWorkerRecorderView(
                documentWorkerController: documentWorkerController,
                recorder: recorder
            )
        )
        controller.modalPresentationStyle = .pageSheet
        controller.useHalfHeightSheet()
        present(controller, animated: true)
    }

    /// Starts observing progress of sync. The sync progress needs to be observed to optimize the list's reloads for big syncs of items in current library.
    private func startObservingSyncProgress() {
        guard let syncController = controllers.userControllers?.syncScheduler.syncController else { return }

        syncController.progressObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] progress in
                guard let self else { return }
                switch progress {
                case .object(let object, let progress, _, let libraryId):
                    if library.identifier == libraryId && object == .item {
                        if let progress = progress, progress.total >= BaseItemsViewController.itemBatchingLimit {
                            // Disable batched reloads when there are a lot of upcoming updates. Batched updates kill the list's performance when many are performed in short period of time.
                            handler?.disableReloadAnimations()
                        }
                    } else {
                        // Re-enable batched reloads when items are synced.
                        handler?.enableReloadAnimations()
                    }

                default:
                    // Re-enable batched reloads when items are synced.
                    handler?.enableReloadAnimations()
                }
            })
            .disposed(by: disposeBag)
    }

    func process(downloadUpdate update: AttachmentDownloader.Update, toOpen: String?, downloader: AttachmentDownloader?, dataUpdate: (ItemsState.DownloadBatchData?) -> Void, attachmentWillOpen: (AttachmentDownloader.Update) -> Void) {
        if let downloader {
            let batchData = ItemsState.DownloadBatchData(batchData: downloader.batchData)
            dataUpdate(batchData)
        }

        guard !update.kind.isProgress && toOpen == update.key else { return }

        attachmentWillOpen(update)

        switch update.kind {
        case .ready:
            coordinatorDelegate?.showAttachment(key: update.key, parentKey: update.parentKey, libraryId: update.libraryId, readerURL: readerURL)
            readerURL = nil

        case .failed(let error):
            coordinatorDelegate?.showAttachmentError(error)

        case .progress, .cancelled:
            break
        }
    }

    private enum DebugReaderError: LocalizedError {
        case invalidInput
        
        var errorDescription: String? {
            switch self {
            case .invalidInput:
                return "Please enter a valid reader commit hash or build zip URL."
            }
        }
    }

    func processDebugReaderAction(tapAction: ItemsCollectionViewHandler.TapAction, completion: @escaping (() -> Void)) {
        guard case .attachment = tapAction else { return }
        let alertController = UIAlertController(title: "Debug Reader", message: "Enter <reader commit hash> or <build zip URL>", preferredStyle: .alert)
        alertController.addTextField { textField in
            textField.placeholder = "<reader commit hash> or <build zip URL>"
            textField.autocapitalizationType = .none
            textField.autocorrectionType = .no
            textField.keyboardType = .default
            textField.text = Defaults.shared.lastDebugReaderHashOrURL
        }
        alertController.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        alertController.addAction(UIAlertAction(title: L10n.ok, style: .default) { [weak self, weak alertController] _ in
            guard let self, let hashOrURL = alertController?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !hashOrURL.isEmpty else {
                showError(DebugReaderError.invalidInput)
                return
            }
            let url: URL?
            var hash: String?
            if hashOrURL.starts(with: "http://") || hashOrURL.starts(with: "https://") {
                url = URL(string: hashOrURL)
            } else if let uuidString = Defaults.shared.debugReaderUUIDByHash[hashOrURL] {
                Defaults.shared.lastDebugReaderHashOrURL = hashOrURL
                readerURL = FileData.directory(rootPath: Files.cachesRootPath, relativeComponents: ["Zotero", uuidString, "ios"]).createUrl()
                completion()
                return
            } else {
                url = URL(string: "https://zotero-download.s3.amazonaws.com/ci/reader/\(hashOrURL).zip")
                hash = hashOrURL
            }
            guard let url, let debugReaderQueue else {
                cache(uuidString: nil, for: hash, hashOrURL: nil)
                showError(DebugReaderError.invalidInput)
                return
            }
            let temporaryDirectory = Files.temporaryDirectory
            let fileExtension = url.pathExtension
            let fileName = url.deletingPathExtension().lastPathComponent
            let zipFile = FileData(rootPath: temporaryDirectory.rootPath, relativeComponents: temporaryDirectory.relativeComponents, name: fileName, ext: fileExtension)
            let request = FileRequest(url: url, destination: zipFile)
            controllers.apiClient
                .download(request: request, queue: debugReaderQueue)
                .subscribe(onNext: { request in
                    request.resume()
                }, onError: { [weak self] error in
                    cache(uuidString: nil, for: hash, hashOrURL: nil)
                    guard let self else { return }
                    readerURL = nil
                    showError(error)
                }, onCompleted: { [weak self] in
                    guard let self else { return }
                    do {
                        let destinationURL = zipFile.createRelativeUrl()
                        try FileManager.default.unzipItem(at: zipFile.createUrl(), to: destinationURL)
                        try? controllers.fileStorage.remove(zipFile)
                        cache(uuidString: destinationURL.lastPathComponent, for: hash, hashOrURL: hashOrURL)
                        readerURL = destinationURL.appending(path: "ios")
                        DispatchQueue.main.async {
                            completion()
                        }
                    } catch {
                        cache(uuidString: nil, for: hash, hashOrURL: nil)
                        readerURL = nil
                        showError(error)
                    }
                })
                .disposed(by: disposeBag)
        })
        present(alertController, animated: true)

        func cache(uuidString: String?, for hash: String?, hashOrURL: String?) {
            if let hash {
                var debugReaderUUIDByHash = Defaults.shared.debugReaderUUIDByHash
                debugReaderUUIDByHash[hash] = uuidString
                Defaults.shared.debugReaderUUIDByHash = debugReaderUUIDByHash
            }
            Defaults.shared.lastDebugReaderHashOrURL = hashOrURL
        }

        func showError(_ error: Error) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let alert = UIAlertController(title: L10n.error, message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: L10n.ok, style: .cancel))
                present(alert, animated: true)
            }
        }
    }

    // MARK: - To override

    var library: Library {
        return Library(identifier: .custom(.myLibrary), name: "", metadataEditable: false, filesEditable: false)
    }
    
    var collection: Collection {
        return .init(custom: .all)
    }

    var toolbarData: ItemsToolbarController.Data {
        return .init(
            isEditing: false,
            selectedItems: [],
            filters: [],
            sortType: .default,
            allowsManualSort: true,
            downloadBatchData: nil,
            remoteDownloadBatchData: nil,
            identifierLookupBatchData: .zero,
            showsDocumentWorkerRecorder: false,
            itemCount: 0
        )
    }

    func search(for term: String) {}

    func tagSelectionDidChange(selected: Set<String>) {}

    func process(barButtonItemAction: RightBarButtonItem, sender: UIBarButtonItem) {}

    func downloadsFilterDidChange(enabled: Bool) {}

    /// Actions of the context menu of the item in the given row, for the menu bar.
    func contextMenuActions(at row: Int) -> [ItemAction] { return [] }

    /// Performs an action of the menu bar on the selected items.
    func perform(itemAction: ItemAction.Kind) {}

    /// Selects every item, starting the selection if needed.
    func selectAllItems() {}

    // MARK: - Setups

    func setupTitle() {
        title = traitCollection.horizontalSizeClass == .compact ? collection.name : nil
    }

    private func setupSearchBar() {
        let controller = UISearchController(searchResultsController: nil)
        controller.searchBar.placeholder = L10n.Items.searchTitle
        controller.searchBar.rx
            .text.observe(on: MainScheduler.instance)
            .skip(1)
            .debounce(.milliseconds(150), scheduler: MainScheduler.instance)
            .subscribe(onNext: { [weak self] text in
                self?.search(for: text ?? "")
            })
            .disposed(by: disposeBag)
        controller.obscuresBackgroundDuringPresentation = false
        controller.delegate = self
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.searchController = controller
        updateSearchBarPlacement()
    }

    /// On a narrow or low phone screen the search field would take a row of its own above the items, so it's shown as a button until it's used.
    /// With Liquid Glass that button sits in the bottom toolbar with the filter and sort buttons, within reach of the thumb, as in the system's apps.
    private func updateSearchBarPlacement() {
        guard #available(iOS 26, *) else { return }
        let inToolbar = traitCollection.showsItemsControlsInToolbar
        let placement: UINavigationItem.SearchBarPlacement = inToolbar ? .integratedButton : .automatic
        navigationItem.searchBarPlacementAllowsToolbarIntegration = inToolbar
        guard navigationItem.preferredSearchBarPlacement != placement else { return }
        navigationItem.preferredSearchBarPlacement = placement
    }

    func setupRightBarButtonItems(expectedItems: [RightBarButtonItem]) {
        let searchItem: UIBarButtonItem?
        if #available(iOS 26.0, *) {
            searchItem = navigationItem.searchBarPlacementBarButtonItem
        } else {
            searchItem = nil
        }
        let currentItems = (self.navigationItem.rightBarButtonItems ?? []).filter({ $0 !== searchItem }).compactMap({ RightBarButtonItem(rawValue: $0.tag) })
        guard currentItems != expectedItems else { return }
        var items: [UIBarButtonItem] = expectedItems.compactMap({ createRightBarButtonItem($0) }).reversed()
        if let searchItem, items.first?.tag == RightBarButtonItem.itemPane.rawValue {
            // The item pane button goes at the far end, after the search field, next to the pane it shows and hides.
            items.insert(searchItem, at: 1)
        }
        self.navigationItem.rightBarButtonItems = items

        func createRightBarButtonItem(_ type: RightBarButtonItem) -> UIBarButtonItem? {
            var image: UIImage?
            var title: String?
            let accessibilityLabel: String

            switch type {
            case .deselectAll:
                title = L10n.Items.deselectAll
                accessibilityLabel = L10n.Accessibility.Items.deselectAllItems

            case .selectAll:
                title = L10n.Items.selectAll
                accessibilityLabel = L10n.Accessibility.Items.selectAllItems

            case .done:
                title = L10n.done
                accessibilityLabel = L10n.done

            case .select:
                title = L10n.select
                accessibilityLabel = L10n.Accessibility.Items.selectItems

            case .add:
                image = UIImage(systemName: "plus")
                accessibilityLabel = L10n.Items.new
                title = L10n.Items.new

            case .emptyTrash:
                title = L10n.Collections.emptyTrash
                accessibilityLabel = L10n.Collections.emptyTrash

            case .itemPane:
                image = UIImage(systemName: "sidebar.trailing")
                title = L10n.Menu.View.hideItemPane
                accessibilityLabel = L10n.Menu.View.hideItemPane
            }

            let primaryAction = UIAction { [weak self] action in
                guard let self, let sender = action.sender as? UIBarButtonItem else { return }
                process(barButtonItemAction: type, sender: sender)
            }
            let item = UIBarButtonItem(title: title, image: image, primaryAction: primaryAction)
            item.tag = type.rawValue
            item.accessibilityLabel = accessibilityLabel
            return item
        }
    }
}

extension BaseItemsViewController: FiltersDelegate {
    var currentLibrary: Library {
        return library
    }

    func tagOptionsDidChange() {
        updateTagFilter(filters: toolbarData.filters, collectionId: collection.identifier, libraryId: library.identifier)
    }

    var supportsAdvancedSearch: Bool {
        return self is ItemsViewController
    }

    func advancedSearchRequested() {
        (self as? ItemsToolbarControllerDelegate)?.showAdvancedSearch()
    }
}

extension BaseItemsViewController: UISearchControllerDelegate {
    func didDismissSearchController(_ searchController: UISearchController) {
        search(for: "")
    }
}

// MARK: - Menu bar

extension BaseItemsViewController: MainMenuActions {
    private typealias Actions = MainMenuActions

    /// Commands of the menu bar which act on the selected items, and what they do.
    private static let itemActions: [Selector: ItemAction.Kind] = [
        #selector(Actions.zoteroCopyCitation(_:)): .copyCitation,
        #selector(Actions.zoteroCopyBibliography(_:)): .copyBibliography,
        #selector(Actions.zoteroCreateBibliographyFromItems(_:)): .createBibliography,
        #selector(Actions.zoteroGenerateReportFromItems(_:)): .generateReport,
        #selector(Actions.zoteroExportItems(_:)): .export,
        #selector(Actions.zoteroAddToCollection(_:)): .addToCollection,
        #selector(Actions.zoteroRemoveFromCollection(_:)): .removeFromCollection,
        #selector(Actions.zoteroRemoveFromRecentlyRead(_:)): .removeFromRecentlyRead,
        #selector(Actions.zoteroDuplicateItem(_:)): .duplicate,
        #selector(Actions.zoteroCreateParentItem(_:)): .createParent,
        #selector(Actions.zoteroRetrieveMetadata(_:)): .retrieveMetadata,
        #selector(Actions.zoteroDownloadFiles(_:)): .download,
        #selector(Actions.zoteroRemoveDownloadedFiles(_:)): .removeDownload,
        #selector(Actions.zoteroRestoreToLibrary(_:)): .restore
    ]

    /// What the selected items allow. One item allows what its context menu offers, several what the toolbar offers while selecting.
    private var availableItemActions: Set<ItemAction.Kind> {
        let data = toolbarData
        guard data.isEditing, !data.selectedItems.isEmpty else { return [] }
        if data.selectedItems.count == 1, let row = handler?.selectedRows.first {
            return Set(contextMenuActions(at: row).map({ $0.type }))
        }
        var actions = Set(toolbarController?.editingActions.map({ $0.type }) ?? [])
        // The toolbar's Share creates a bibliography, so the other citation commands apply too
        if actions.contains(.share) {
            actions.formUnion(ItemAction.citeMenuKinds)
        }
        return actions
    }

    /// The item action of "Move to Trash", which deletes permanently in the trash.
    private var trashAction: ItemAction.Kind {
        return collection.identifier.isTrash ? .delete : .trash
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // ⇧⌘C copies notes in the note format, as on desktop
        if action == #selector(zoteroCopyBibliography(_:)) {
            let actions = availableItemActions
            return actions.contains(.copyBibliography) || actions.contains(.copyNotes)
        }
        if let kind = Self.itemActions[action] {
            return availableItemActions.contains(kind)
        }
        switch action {
        case #selector(zoteroMoveToTrash(_:)):
            return availableItemActions.contains(trashAction)

        case #selector(selectAll(_:)):
            let data = toolbarData
            return data.itemCount > 0 && (!data.isEditing || data.selectedItems.count < data.itemCount)

        case #selector(find(_:)):
            return navigationItem.searchController != nil

        case #selector(zoteroSortItems(_:)), #selector(zoteroToggleDownloadedFilesFilter(_:)):
            return self is ItemsToolbarControllerDelegate

        case #selector(zoteroToggleSubcollectionItems(_:)):
            return !collection.identifier.isTrash

        default:
            return super.canPerformAction(action, withSender: sender)
        }
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        switch command.action {
        case #selector(zoteroCopyBibliography(_:)):
            let actions = availableItemActions
            if !actions.contains(.copyBibliography) && actions.contains(.copyNotes) {
                command.title = L10n.Export.copyNote
            } else {
                command.title = ItemAction(type: .copyBibliography).title
            }

        case #selector(zoteroMoveToTrash(_:)):
            command.title = collection.identifier.isTrash ? L10n.Menu.Edit.deletePermanently : L10n.moveToTrash

        case #selector(zoteroSortItems(_:)):
            let sortType = toolbarData.sortType
            switch command.propertyList as? String {
            case MainMenu.sortAscending:
                command.state = sortType.ascending ? .on : .off

            case MainMenu.sortDescending:
                command.state = sortType.ascending ? .off : .on

            default:
                command.state = (command.propertyList as? Int) == sortType.field.rawValue ? .on : .off
            }

        case #selector(zoteroToggleDownloadedFilesFilter(_:)):
            command.state = toolbarData.filters.contains(.downloadedFiles) ? .on : .off

        case #selector(zoteroToggleSubcollectionItems(_:)):
            command.state = Defaults.shared.showSubcollectionItems ? .on : .off

        default:
            break
        }
    }

    private func performItemAction(for selector: Selector) {
        guard let kind = Self.itemActions[selector] else { return }
        perform(itemAction: kind)
    }

    @objc func zoteroCopyCitation(_ sender: Any?) { performItemAction(for: #selector(zoteroCopyCitation(_:))) }
    @objc func zoteroCopyBibliography(_ sender: Any?) {
        let actions = availableItemActions
        if !actions.contains(.copyBibliography) && actions.contains(.copyNotes) {
            perform(itemAction: .copyNotes)
            return
        }
        performItemAction(for: #selector(zoteroCopyBibliography(_:)))
    }
    @objc func zoteroExportItems(_ sender: Any?) { performItemAction(for: #selector(zoteroExportItems(_:))) }
    @objc func zoteroCreateBibliographyFromItems(_ sender: Any?) { performItemAction(for: #selector(zoteroCreateBibliographyFromItems(_:))) }
    @objc func zoteroGenerateReportFromItems(_ sender: Any?) { performItemAction(for: #selector(zoteroGenerateReportFromItems(_:))) }
    @objc func zoteroAddToCollection(_ sender: Any?) { performItemAction(for: #selector(zoteroAddToCollection(_:))) }
    @objc func zoteroRemoveFromCollection(_ sender: Any?) { performItemAction(for: #selector(zoteroRemoveFromCollection(_:))) }
    @objc func zoteroRemoveFromRecentlyRead(_ sender: Any?) { performItemAction(for: #selector(zoteroRemoveFromRecentlyRead(_:))) }
    @objc func zoteroDuplicateItem(_ sender: Any?) { performItemAction(for: #selector(zoteroDuplicateItem(_:))) }
    @objc func zoteroCreateParentItem(_ sender: Any?) { performItemAction(for: #selector(zoteroCreateParentItem(_:))) }
    @objc func zoteroRetrieveMetadata(_ sender: Any?) { performItemAction(for: #selector(zoteroRetrieveMetadata(_:))) }
    @objc func zoteroDownloadFiles(_ sender: Any?) { performItemAction(for: #selector(zoteroDownloadFiles(_:))) }
    @objc func zoteroRemoveDownloadedFiles(_ sender: Any?) { performItemAction(for: #selector(zoteroRemoveDownloadedFiles(_:))) }
    @objc func zoteroRestoreToLibrary(_ sender: Any?) { performItemAction(for: #selector(zoteroRestoreToLibrary(_:))) }

    @objc func zoteroMoveToTrash(_ sender: Any?) {
        perform(itemAction: trashAction)
    }

    override func selectAll(_ sender: Any?) {
        selectAllItems()
    }

    override func find(_ sender: Any?) {
        navigationItem.searchController?.searchBar.becomeFirstResponder()
    }

    @objc func zoteroSortItems(_ sender: Any?) {
        guard let delegate = self as? ItemsToolbarControllerDelegate, let propertyList = (sender as? UICommand)?.propertyList else { return }
        var sortType = toolbarData.sortType
        switch propertyList as? String {
        case MainMenu.sortAscending:
            sortType.ascending = true

        case MainMenu.sortDescending:
            sortType.ascending = false

        default:
            guard let field = (propertyList as? Int).flatMap(ItemsSortType.Field.init(rawValue:)) else { return }
            sortType = ItemsSortType(field: field, ascending: field.defaultOrderAscending)
        }
        delegate.sortTypeChanged(sortType)
    }

    @objc func zoteroToggleDownloadedFilesFilter(_ sender: Any?) {
        (self as? ItemsToolbarControllerDelegate)?.downloadsFilterChanged(enabled: !toolbarData.filters.contains(.downloadedFiles))
    }

    @objc func zoteroToggleSubcollectionItems(_ sender: Any?) {
        Defaults.shared.showSubcollectionItems.toggle()
    }
}
