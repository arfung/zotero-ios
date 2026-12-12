//
//  ItemsViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 20.09.2024.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import Combine
import UIKit
import SwiftUI

import CocoaLumberjackSwift
import RealmSwift
import RxSwift
import WebKit

final class ItemsViewController: BaseItemsViewController {
    private let viewModel: ViewModel<ItemsActionHandler>

    private var dataSource: RItemsCollectionViewDataSource!
    private var resultsToken: NotificationToken?
    private var libraryToken: NotificationToken?
    override var library: Library {
        return viewModel.state.library
    }
    override var collection: Collection {
        return viewModel.state.collection
    }
    override var toolbarData: ItemsToolbarController.Data {
        return toolbarData(from: viewModel.state)
    }

    init(viewModel: ViewModel<ItemsActionHandler>, controllers: Controllers, coordinatorDelegate: (DetailItemsCoordinatorDelegate & DetailNoteEditorCoordinatorDelegate)) {
        self.viewModel = viewModel
        super.init(controllers: controllers, coordinatorDelegate: coordinatorDelegate)
        viewModel.process(action: .loadInitialState)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        dataSource = RItemsCollectionViewDataSource(
            viewModel: viewModel,
            fileDownloader: controllers.userControllers?.fileDownloader,
            recognizerController: controllers.userControllers?.recognizerController,
            schemaController: controllers.schemaController
        )
        handler = ItemsCollectionViewHandler(
            collectionView: collectionView,
            delegate: self,
            dataSource: dataSource,
            dragDropController: controllers.userControllers?.dragDropController
        )
        toolbarController = ItemsToolbarController(viewController: self, data: toolbarData, collection: collection, library: library, delegate: self)
        setupRightBarButtonItems(expectedItems: rightBarButtonItemTypes(for: viewModel.state))
        setupFileObservers()
        setupRecognizerObserver()
        setupAppStateObserver()
        setupSettingsObserver()

        if let term = viewModel.state.searchTerm, !term.isEmpty {
            navigationItem.searchController?.searchBar.text = term
        }
        if let results = viewModel.state.results {
            startObserving(results: results)
        }

        viewModel
            .stateObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                self?.update(state: state)
            })
            .disposed(by: disposeBag)

        func setupFileObservers() {
            NotificationCenter.default
                .rx
                .notification(.attachmentFileDeleted)
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] notification in
                    if let notification = notification.object as? AttachmentFileDeletedNotification {
                        self?.viewModel.process(action: .updateAttachments(notification))
                    }
                })
                .disposed(by: disposeBag)

            let downloader = controllers.userControllers?.fileDownloader
            downloader?.observable
                .observe(on: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak self, weak downloader] update in
                    guard let self else { return }
                    process(
                        downloadUpdate: update,
                        toOpen: viewModel.state.attachmentToOpen,
                        downloader: downloader,
                        dataUpdate: { batchData in
                            self.viewModel.process(action: .updateDownload(update: update, batchData: batchData))
                        },
                        attachmentWillOpen: { update in
                            self.viewModel.process(action: .attachmentOpened(update.key))
                        }
                    )
                })
                .disposed(by: disposeBag)

            let identifierLookupController = controllers.userControllers?.identifierLookupController
            identifierLookupController?.observable
                .observe(on: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak self, weak identifierLookupController] update in
                    guard let self, let identifierLookupController else { return }
                    let batchData = ItemsState.IdentifierLookupBatchData(batchData: identifierLookupController.batchData)
                    viewModel.process(action: .updateIdentifierLookup(update: update, batchData: batchData))
                })
                .disposed(by: disposeBag)

            let remoteDownloader = controllers.userControllers?.remoteFileDownloader
            remoteDownloader?.observable
                .observe(on: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak self, weak remoteDownloader] update in
                    guard let self, let remoteDownloader else { return }
                    let batchData = ItemsState.DownloadBatchData(batchData: remoteDownloader.batchData)
                    viewModel.process(action: .updateRemoteDownload(update: update, batchData: batchData))
                })
                .disposed(by: disposeBag)
        }

        func setupRecognizerObserver() {
            let recognizerController = controllers.userControllers?.recognizerController
            recognizerController?.updates
                .observe(on: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak viewModel] update in
                    guard let viewModel, case .createParentForItem(let libraryId, let key) = update.task.kind, viewModel.state.library.identifier == libraryId else { return }
                    viewModel.process(action: .updateMetadataRetrieval(itemKey: key, update: update.kind))
                })
                .disposed(by: disposeBag)
        }

        func setupAppStateObserver() {
            NotificationCenter.default
                .rx
                .notification(UIContentSizeCategory.didChangeNotification)
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] _ in
                    guard let self else { return }
                    viewModel.process(action: .clearTitleCache)
                    handler?.reloadAll()
                })
                .disposed(by: disposeBag)
        }

        func setupSettingsObserver() {
            NotificationCenter.default
                .rx
                .notification(.showSubcollectionItemsChanged)
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] _ in
                    guard let self else { return }
                    viewModel.process(action: .applySettings)
                })
                .disposed(by: disposeBag)
        }
    }

    deinit {
        DDLogInfo("ItemsViewController deinitialized")
    }

    // MARK: - UI state

    private func update(state: ItemsState) {
        if state.changes.contains(.results), let results = state.results {
            self.startObserving(results: results)
        } else if state.changes.contains(.attachmentsRemoved) {
            handler?.attachmentAccessoriesChanged()
        } else {
            for itemUpdate in state.updateItems {
                switch itemUpdate.kind {
                case .accessory:
                    let accessory = state.itemAccessories[itemUpdate.key].flatMap({ ItemCellModel.createAccessory(from: $0, fileDownloader: controllers.userControllers?.fileDownloader) })
                    handler?.updateCell(key: itemUpdate.key, withAccessory: accessory)

                case .subtitle(let subtitle):
                    handler?.updateCell(key: itemUpdate.key, withSubtitle: subtitle)
                }
            }
        }

        if state.changes.contains(.editing) {
            handler?.set(editing: state.isEditing, animated: true)
            setupRightBarButtonItems(expectedItems: rightBarButtonItemTypes(for: state))
            updateItemPaneButton()
            toolbarController?.createToolbarItems(data: toolbarData(from: state))
        }

        if state.changes.contains(.selectAll) {
            if state.selectedItems.isEmpty {
                handler?.deselectAll()
            } else {
                handler?.selectAll()
            }
        }

        if state.changes.contains(.selection) || state.changes.contains(.library) {
            setupRightBarButtonItems(expectedItems: rightBarButtonItemTypes(for: state))
            updateItemPaneButton()
            toolbarController?.reloadToolbarItems(for: toolbarData(from: state))
        }

        if state.changes.contains(.filters) || state.changes.contains(.batchData) || state.changes.contains(.results) {
            toolbarController?.reloadToolbarItems(for: toolbarData(from: state))
        }

        if let key = state.itemKeyToDuplicate {
            coordinatorDelegate?.showItemDetail(
                for: .duplication(itemKey: key, collectionKey: self.viewModel.state.collection.identifier.key),
                libraryId: self.viewModel.state.library.identifier,
                scrolledToKey: nil,
                animated: true
            )
        }

        if let error = state.error {
            process(error: error, state: state)
        }

        func process(error: ItemsError, state: ItemsState) {
            // Perform additional actions for individual errors if needed
            switch error {
            case .itemMove, .deletion, .deletionFromCollection, .deletionFromRecentlyRead:
                if let results = state.results {
                    dataSource.apply(snapshot: snapshot(of: results))
                }

            case .dataLoading, .collectionAssignment, .noteSaving, .attachmentAdding, .duplicationLoading:
                break
            }

            // Show appropriate message
            coordinatorDelegate?.show(error: error)
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        updateItemDetailPlacement()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The list may have been reloaded while covered, e.g. by the reader.
        handler?.updateInspectedSelection()
    }

    // MARK: - Item info

    /// Follows the split view, which shows the item info beside the list while it isn't collapsed.
    func updateItemDetailPlacement() {
        guard let handler else { return }
        let mainController = splitViewController as? MainViewController
        handler.showsItemDetailBeside = mainController?.hasItemPane ?? false
        handler.isItemPaneHidden = mainController?.isItemPaneHidden ?? false
        if mainController?.showsItemDetailInInspector == true {
            handler.inspectedKey = mainController?.inspectedItemDetailController?.key
        }
        setupRightBarButtonItems(expectedItems: rightBarButtonItemTypes(for: viewModel.state))
        updateItemPaneButton()
    }

    /// The item selected in the list for the item pane.
    var itemPaneKey: String? {
        return handler?.inspectedKey
    }

    private func updateItemPaneButton() {
        guard let item = navigationItem.rightBarButtonItems?.first(where: { $0.tag == RightBarButtonItem.itemPane.rawValue }) else { return }
        let isHidden = (splitViewController as? MainViewController)?.isItemPaneHidden ?? false
        item.accessibilityLabel = isHidden ? L10n.Menu.View.showItemPane : L10n.Menu.View.hideItemPane
    }

    /// The item info beside the list shows the item, or nothing.
    func inspectorDidShow(itemKey: String?) {
        handler?.inspectedKey = itemKey
    }

    // MARK: - Actions

    // MARK: - Menu bar

    override func contextMenuActions(at row: Int) -> [ItemAction] {
        return dataSource.createContextMenuActions(at: row)
    }

    override func perform(itemAction: ItemAction.Kind) {
        process(action: itemAction, for: viewModel.state.selectedItems, button: nil, contextualActionCompletion: nil)
    }

    override func selectAllItems() {
        if !viewModel.state.isEditing {
            viewModel.process(action: .startEditing)
        }
        if viewModel.state.selectedItems.count != dataSource.itemCount {
            viewModel.process(action: .toggleSelectionState)
        }
    }

    /// Whether items can be added here, like with the add button.
    private var canAddItems: Bool {
        return viewModel.state.library.metadataEditable && viewModel.state.collection.identifier != .custom(.publications)
    }

    override func search(for term: String) {
        self.viewModel.process(action: .search(term))
    }

    private func process(action: ItemAction.Kind, for selectedKeys: Set<String>, button: UIBarButtonItem?, contextualActionCompletion: ItemContextualActionCompletion?) {
        var completed: Bool? = false
        defer {
            if let contextualActionCompletion, let completed {
                contextualActionCompletion(completed)
            }
        }
        switch action {
        case .delete, .restore, .sort, .debugReader, .filter:
            break

        case .addToCollection:
            // Attachments and notes of items can't be in collections, so only items are added.
            let selectedKeys = dataSource.keysWithoutChildren(selectedKeys)
            guard !selectedKeys.isEmpty, let coordinatorDelegate else { return }
            completed = nil
            coordinatorDelegate.showCollectionsPicker(
                in: library,
                cancelled: {
                    contextualActionCompletion?(false)
                },
                completed: { [weak self] collections in
                    self?.viewModel.process(action: .assignItemsToCollections(items: selectedKeys, collections: collections))
                    contextualActionCompletion?(true)
                }
            )

        case .createParent:
            guard let key = selectedKeys.first, case .attachment(let attachment, _) = viewModel.state.itemAccessories[key] else { return }
            coordinatorDelegate?.showItemDetail(
                for: .creation(type: ItemTypes.document, child: attachment, collectionsSource: .fromChildren),
                libraryId: library.identifier,
                scrolledToKey: nil,
                animated: true
            )
            completed = true

        case .retrieveMetadata:
            guard let key = selectedKeys.first,
                  case .attachment(let attachment, let parentKey) = viewModel.state.itemAccessories[key],
                  parentKey == nil,
                  let file = attachment.file as? FileData,
                  RecognizerController.canRecognize(contentType: file.mimeType),
                  attachment.location != nil,
                  let downloader = controllers.userControllers?.fileDownloader,
                  let recognizerController = controllers.userControllers?.recognizerController
            else { return }
            let libraryId = library.identifier
            downloader.downloadIfNeeded(attachment: attachment, parentKey: nil) { [weak coordinatorDelegate] result in
                switch result {
                case .success:
                    _ = recognizerController.queue(task: RecognizerController.Task(file: file, kind: .createParentForItem(libraryId: libraryId, key: key)))

                case .failure(let error):
                    coordinatorDelegate?.showAttachmentError(error)
                }
            }
            completed = true

        case .duplicate:
            guard let key = selectedKeys.first else { return }
            viewModel.process(action: .loadItemToDuplicate(key))
            completed = true

        case .removeFromCollection:
            guard !selectedKeys.isEmpty, let coordinatorDelegate else { return }
            completed = nil
            coordinatorDelegate.showRemoveFromCollectionQuestion(
                count: viewModel.state.selectedItems.count,
                cancelAction: {
                    contextualActionCompletion?(false)
                },
                confirmAction: { [weak self] in
                    self?.viewModel.process(action: .deleteItemsFromCollection(selectedKeys))
                    contextualActionCompletion?(true)
                }
            )

        case .trash:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .trashItems(selectedKeys))
            completed = true

        case .share:
            guard !selectedKeys.isEmpty else { return }
            coordinatorDelegate?.showShare(using: self, button: button, for: dataSource.orderedKeys(selectedKeys), libraryId: library.identifier)
            completed = true

        case .createBibliography:
            guard !selectedKeys.isEmpty else { return }
            coordinatorDelegate?.showCiteExport(for: dataSource.orderedKeys(selectedKeys), libraryId: library.identifier)
            completed = true

        case .export:
            guard !selectedKeys.isEmpty else { return }
            var presenter: UIViewController = self
            if let searchController = navigationItem.searchController, searchController.isActive {
                presenter = searchController
            }
            coordinatorDelegate?.showExport(using: presenter, for: dataSource.orderedKeys(selectedKeys), libraryId: library.identifier)
            completed = true

        case .generateReport:
            guard !selectedKeys.isEmpty else { return }
            var presenter: UIViewController = self
            if let searchController = navigationItem.searchController, searchController.isActive {
                presenter = searchController
            }
            coordinatorDelegate?.showReport(using: presenter, for: dataSource.orderedKeys(selectedKeys), libraryId: library.identifier)
            completed = true

        case .copyNotes:
            guard !selectedKeys.isEmpty else { return }
            var presenter: UIViewController = self
            if let searchController = navigationItem.searchController, searchController.isActive {
                presenter = searchController
            }
            coordinatorDelegate?.copyNotes(using: presenter, for: dataSource.orderedKeys(selectedKeys), libraryId: library.identifier)
            completed = true

        case .citeWithPage:
            guard !selectedKeys.isEmpty else { return }
            var presenter: UIViewController = self
            if let searchController = navigationItem.searchController, searchController.isActive {
                presenter = searchController
            }
            coordinatorDelegate?.showCitation(using: presenter, for: dataSource.orderedKeys(selectedKeys), libraryId: library.identifier, locator: nil, annotationsSource: nil, delegate: nil)
            completed = true

        case .copyBibliography:
            guard !selectedKeys.isEmpty else { return }
            var presenter: UIViewController = self
            if let searchController = navigationItem.searchController, searchController.isActive {
                presenter = searchController
            }
            coordinatorDelegate?.copyBibliography(using: presenter, for: dataSource.orderedKeys(selectedKeys), libraryId: library.identifier, delegate: nil)
            completed = true

        case .copyCitation:
            guard !selectedKeys.isEmpty else { return }
            var presenter: UIViewController = self
            if let searchController = navigationItem.searchController, searchController.isActive {
                presenter = searchController
            }
            coordinatorDelegate?.copyCitation(using: presenter, for: dataSource.orderedKeys(selectedKeys), libraryId: library.identifier)
            completed = true

        case .download:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .download(selectedKeys))
            completed = true

        case .removeDownload:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .removeDownloads(selectedKeys))
            completed = true

        case .removeFromRecentlyRead:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .removeFromRecentlyRead(selectedKeys))
            completed = true

        case .getStructuredText:
            guard let key = selectedKeys.first,
                  case .attachment(let attachment, let parentKey) = viewModel.state.itemAccessories[key],
                  attachment.supportsStructuredDocumentTextExtraction,
                  let file = attachment.file as? FileData,
                  attachment.location != nil,
                  let downloader = controllers.userControllers?.fileDownloader,
                  let documentWorkerController = controllers.userControllers?.documentWorkerController
            else { return }
            downloader.downloadIfNeeded(attachment: attachment, parentKey: parentKey) { [weak coordinatorDelegate] result in
                switch result {
                case .success:
                    let worker = DocumentWorkerController.Worker(file: file, kind: .oneOff, priority: .default)
                    _ = documentWorkerController.queue(work: .structuredDocumentText, in: worker)

                case .failure(let error):
                    coordinatorDelegate?.showAttachmentError(error)
                }
            }
            completed = true
        }
    }

    override func process(barButtonItemAction: BaseItemsViewController.RightBarButtonItem, sender: UIBarButtonItem) {
        switch barButtonItemAction {
        case .add:
            coordinatorDelegate?.showAddActions(viewModel: viewModel, button: sender)

        case .deselectAll, .selectAll:
            viewModel.process(action: .toggleSelectionState)

        case .done:
            viewModel.process(action: .stopEditing)

        case .emptyTrash:
            break

        case .itemPane:
            guard let mainController = splitViewController as? MainViewController else { return }
            mainController.setItemPaneHidden(!mainController.isItemPaneHidden)

        case .select:
            viewModel.process(action: .startEditing)
        }
    }

    private func startObserving(results: Results<RItem>) {
        resultsToken = results.observe(keyPaths: RItem.observableKeypathsForItemList, { [weak self] changes in
            guard let self else { return }
            switch changes {
            case .initial(let results):
                dataSource.apply(snapshot: snapshot(of: results))
                toolbarController?.reloadToolbarItems(for: toolbarData(from: viewModel.state))
                updateTagFilter(filters: viewModel.state.filters, collectionId: collection.identifier, libraryId: library.identifier)

            case .update(let results, let deletions, let insertions, let modifications):
                let frozenResults = snapshot(of: results)
                let correctedModifications = Database.correctedModifications(from: modifications, insertions: insertions, deletions: deletions)
                viewModel.process(action: .updateKeys(items: frozenResults, deletions: deletions, insertions: insertions, modifications: correctedModifications))
                dataSource.apply(snapshot: frozenResults, modifications: modifications, insertions: insertions, deletions: deletions) { [weak self] in
                    guard let self else { return }
                    toolbarController?.reloadToolbarItems(for: toolbarData(from: viewModel.state))
                    updateTagFilter(filters: viewModel.state.filters, collectionId: collection.identifier, libraryId: library.identifier)
                }

            case .error(let error):
                DDLogError("ItemsViewController: could not load results - \(error)")
                viewModel.process(action: .observingFailed)
            }
        })
    }

    /// A frozen copy of `results` that is cheap to read on the main thread.
    ///
    /// Until one of its items is read, a `Results` backed by a query runs the whole query again for every `count`, and `freeze()` copies the query
    /// rather than its matches. With a search term the query is slow (half a second in a library of 6,000 items), so the items list, which reads
    /// the count, ran it several times per keystroke on the main thread. Reading the first item makes `results` take the matches Realm already found
    /// on its background notification thread, and the frozen copy keeps them.
    private func snapshot(of results: Results<RItem>) -> Results<RItem> {
        _ = results.first
        return results.freeze()
    }

    // MARK: - Tag filter delegate

    override func tagSelectionDidChange(selected: Set<String>) {
        if selected.isEmpty {
            if let tags = viewModel.state.filters.compactMap({ $0.tags }).first {
                viewModel.process(action: .disableFilter(.tags(tags)))
            }
        } else {
            viewModel.process(action: .enableFilter(.tags(selected)))
        }
    }

    override func downloadsFilterDidChange(enabled: Bool) {
        if enabled {
            viewModel.process(action: .enableFilter(.downloadedFiles))
        } else {
            viewModel.process(action: .disableFilter(.downloadedFiles))
        }
    }

    // MARK: - Helpers

    private func toolbarData(from state: ItemsState) -> ItemsToolbarController.Data {
        return .init(
            isEditing: state.isEditing,
            selectedItems: state.selectedItems,
            filters: state.filters,
            sortType: state.sortType,
            allowsManualSort: state.collection.identifier.allowsManualSort,
            downloadBatchData: state.downloadBatchData,
            remoteDownloadBatchData: state.remoteDownloadBatchData,
            identifierLookupBatchData: state.identifierLookupBatchData,
            showsDocumentWorkerRecorder: controllers.userControllers?.documentWorkerController.recorder != nil,
            // Counted from the list's frozen snapshot: counting `state.results` would run its query on the main thread.
            itemCount: dataSource.itemCount
        )
    }

    private func rightBarButtonItemTypes(for state: ItemsState) -> [RightBarButtonItem] {
        var selectItems = rightBarButtonSelectItemTypes(for: state)
        if state.library.metadataEditable, state.collection.identifier != .custom(.publications) {
            selectItems.insert(.add, at: 0)
        }
        if (splitViewController as? MainViewController)?.hasItemPane == true {
            // At the trailing end, next to the pane it shows and hides.
            selectItems.append(.itemPane)
        }
        return selectItems

        func rightBarButtonSelectItemTypes(for state: ItemsState) -> [RightBarButtonItem] {
            if !state.isEditing {
                return [.select]
            }
            if state.selectedItems.count == dataSource.itemCount {
                return [.deselectAll, .done]
            }
            return [.selectAll, .done]
        }
    }
}

extension ItemsViewController: ItemsCollectionViewHandlerDelegate {
    var collectionKey: String? {
        return collection.identifier.key
    }

    var isInViewHierarchy: Bool {
        return view.window != nil
    }

    func process(tapAction: ItemsCollectionViewHandler.TapAction) {
        resetActiveSearch()

        switch tapAction {
        case .metadata(let object):
            coordinatorDelegate?.showItemDetail(for: .preview(key: object.key), libraryId: viewModel.state.library.identifier, scrolledToKey: nil, animated: true)

        case .attachment(let attachment, let parentKey):
            viewModel.process(action: .openAttachment(attachment: attachment, parentKey: parentKey))

        case .doi(let doi, let itemKey):
            coordinatorDelegate?.showWebpage(doi: doi, parentKey: itemKey, libraryId: viewModel.state.library.identifier)

        case .url(let url, let itemKey):
            coordinatorDelegate?.showWebpage(url: url, parentKey: itemKey, libraryId: viewModel.state.library.identifier, forSaving: false)

        case .selectItem(let object):
            viewModel.process(action: .selectItem(object.key))

        case .deselectItem(let object):
            viewModel.process(action: .deselectItem(object.key))

        case .note(let object):
            guard let item = object as? RItem, let note = Note(item: item) else { return }
            let tags = Array(item.tags.map({ Tag(tag: $0) }))
            coordinatorDelegate?.showNote(library: viewModel.state.library, kind: .edit(key: note.key), text: note.text, tags: tags, parentTitleData: nil, title: note.title, saveCallback: nil)
        }

        func resetActiveSearch() {
            guard let searchBar = navigationItem.searchController?.searchBar else { return }
            searchBar.resignFirstResponder()
        }
    }

    func process(action: ItemAction.Kind, at indexPath: IndexPath, contextualActionCompletion: ItemContextualActionCompletion?) {
        if action == .debugReader {
            guard let tapAction = dataSource.tapAction(for: indexPath) else {
                contextualActionCompletion?(false)
                return
            }
            processDebugReaderAction(tapAction: tapAction) { [weak self] in
                self?.process(tapAction: tapAction)
                contextualActionCompletion?(true)
            }
            return
        }
        guard let object = dataSource.object(at: indexPath.item) else {
            contextualActionCompletion?(false)
            return
        }
        process(action: action, for: [object.key], button: nil, contextualActionCompletion: contextualActionCompletion)
    }

    func process(dragAndDropAction action: ItemsCollectionViewHandler.DragAndDropAction) {
        switch action {
        case .moveItems(let keys, let toKey):
            viewModel.process(action: .moveItems(keys: keys, toItemKey: toKey))

        case .tagItem(let key, let libraryId, let tags):
            viewModel.process(action: .tagItem(itemKey: key, libraryId: libraryId, tagNames: tags))
        }
    }
}

extension ItemsViewController: ItemsToolbarControllerDelegate {
    func process(action: ItemAction.Kind, button: UIBarButtonItem) {
        process(action: action, for: viewModel.state.selectedItems, button: button, contextualActionCompletion: nil)
    }

    func showLookup() {
        coordinatorDelegate?.showLookup()
    }

    func showFilters(button: UIBarButtonItem) {
        coordinatorDelegate?.showFilters(filters: viewModel.state.filters, filtersDelegate: self, button: button)
    }

    func sortTypeChanged(_ sortType: ItemsSortType) {
        viewModel.process(action: .setSortType(sortType))
    }

    func downloadsFilterChanged(enabled: Bool) {
        if enabled {
            viewModel.process(action: .enableFilter(.downloadedFiles))
        } else {
            viewModel.process(action: .disableFilter(.downloadedFiles))
        }
    }

    func showAdvancedSearch() {
        let current = viewModel.state.filters.lazy.compactMap({ $0.advancedSearch }).first
        coordinatorDelegate?.showAdvancedSearch(search: current, library: viewModel.state.library, collection: viewModel.state.collection) { [weak self] search in
            self?.apply(advancedSearch: search)
        }
    }

    func clearAdvancedSearch() {
        apply(advancedSearch: nil)
    }

    private func apply(advancedSearch search: AdvancedSearch?) {
        if let search {
            viewModel.process(action: .enableFilter(.advancedSearch(search)))
        } else if let current = viewModel.state.filters.first(where: { $0.isAdvancedSearch }) {
            viewModel.process(action: .disableFilter(current))
        }
    }
}

extension ItemsViewController: DetailCoordinatorAttachmentProvider {
    func attachment(for key: String, parentKey: String?, libraryId: LibraryIdentifier) -> (Attachment, UIPopoverPresentationControllerSourceItem)? {
        guard let handler else { return nil }
        // An attachment is shown in its own row when its parent is expanded, and as the accessory of its parent when it's the main one.
        for rowKey in [key, parentKey].compactMap({ $0 }) {
            guard let attachment = viewModel.state.itemAccessories[rowKey]?.attachment, attachment.key == key else { continue }
            return (attachment, handler.sourceItemForCell(for: rowKey))
        }
        return nil
    }
}

// MARK: - Menu bar

extension ItemsViewController {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(zoteroNewItem(_:)), #selector(zoteroAddByIdentifier(_:)), #selector(zoteroScanBarcode(_:)), #selector(zoteroNewNote(_:)):
            return canAddItems

        case #selector(zoteroAddFile(_:)):
            return canAddItems && viewModel.state.library.filesEditable

        case #selector(zoteroAdvancedSearch(_:)):
            return !viewModel.state.collection.identifier.isTrash

        case #selector(zoteroToggleColoredTag(_:)):
            guard let position = (sender as? UICommand)?.propertyList as? Int else { return false }
            return canEditTagsWithKeys && coloredTag(at: position) != nil

        case #selector(zoteroRemoveColoredTags(_:)):
            return canEditTagsWithKeys

        default:
            return super.canPerformAction(action, withSender: sender)
        }
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        guard command.action == #selector(zoteroToggleColoredTag(_:)), let position = command.propertyList as? Int else { return }
        if let tag = coloredTag(at: position) {
            command.title = L10n.Tags.toggleColored(tag.name)
            command.attributes = []
        } else {
            command.attributes = .hidden
        }
    }

    // MARK: - Colored tags

    /// Items which the number keys tag: the selected ones, or the one shown when not selecting.
    private var keyTaggedItemKeys: Set<String> {
        if viewModel.state.isEditing {
            return viewModel.state.selectedItems
        }
        guard let row = handler?.selectedRows.first, let key = dataSource.object(at: row)?.key else { return [] }
        return [key]
    }

    private var canEditTagsWithKeys: Bool {
        return !MainMenu.isEditingText && viewModel.state.library.metadataEditable && !viewModel.state.collection.identifier.isTrash && !keyTaggedItemKeys.isEmpty
    }

    private func coloredTag(at position: Int) -> Tag? {
        guard let dbStorage = controllers.userControllers?.dbStorage else { return nil }
        var tag: Tag?
        try? dbStorage.perform(on: .main) { coordinator in
            let colored = try coordinator.perform(request: ReadColoredTagsDbRequest(libraryId: viewModel.state.library.identifier)).sorted(byKeyPath: "order")
            if position < colored.count {
                tag = Tag(tag: colored[position])
            }
        }
        return tag
    }

    @objc func zoteroToggleColoredTag(_ sender: Any?) {
        guard let position = (sender as? UICommand)?.propertyList as? Int,
              let tag = coloredTag(at: position),
              let dbStorage = controllers.userControllers?.dbStorage
        else { return }
        let request = ToggleTagOnItemsDbRequest(keys: keyTaggedItemKeys, libraryId: viewModel.state.library.identifier, tagName: tag.name)
        perform(tagRequest: request, dbStorage: dbStorage)
    }

    @objc func zoteroRemoveColoredTags(_ sender: Any?) {
        guard let dbStorage = controllers.userControllers?.dbStorage else { return }
        perform(tagRequest: RemoveColoredTagsFromItemsDbRequest(keys: keyTaggedItemKeys, libraryId: viewModel.state.library.identifier), dbStorage: dbStorage)
    }

    private func perform<Request: DbRequest>(tagRequest: Request, dbStorage: DbStorage) {
        do {
            try dbStorage.perform(request: tagRequest, on: .main)
        } catch let error {
            DDLogError("ItemsViewController: can't change colored tags - \(error)")
        }
    }

    @objc func zoteroNewItem(_ sender: Any?) {
        coordinatorDelegate?.perform(addAction: .manual, viewModel: viewModel)
    }

    @objc func zoteroAddByIdentifier(_ sender: Any?) {
        coordinatorDelegate?.perform(addAction: .lookup, viewModel: viewModel)
    }

    @objc func zoteroScanBarcode(_ sender: Any?) {
        coordinatorDelegate?.perform(addAction: .barcode, viewModel: viewModel)
    }

    @objc func zoteroNewNote(_ sender: Any?) {
        coordinatorDelegate?.perform(addAction: .note, viewModel: viewModel)
    }

    @objc func zoteroAddFile(_ sender: Any?) {
        coordinatorDelegate?.perform(addAction: .file, viewModel: viewModel)
    }

    @objc func zoteroAdvancedSearch(_ sender: Any?) {
        showAdvancedSearch()
    }
}
