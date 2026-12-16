//
//  ItemsCollectionViewHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 24/02/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RealmSwift
import RxSwift

typealias ItemContextualActionCompletion = (Bool) -> Void

protocol ItemsCollectionViewHandlerDelegate: AnyObject {
    var isInViewHierarchy: Bool { get }
    var collectionKey: String? { get }
    var library: Library { get }

    func process(action: ItemAction.Kind, at indexPath: IndexPath, contextualActionCompletion: ItemContextualActionCompletion?)
    func process(tapAction action: ItemsCollectionViewHandler.TapAction)
    func process(dragAndDropAction action: ItemsCollectionViewHandler.DragAndDropAction)
}

/// What a row of the items list shows.
struct ItemsListCellData {
    let model: ItemCellModel
    let disclosure: ItemCell.Disclosure
    /// Whether the row is an attachment or a note shown under its expanded parent.
    let isChild: Bool
}

/// The rows of the items list. Rows are counted in the list, which includes the children of expanded items.
protocol ItemsCollectionViewDataSource: AnyObject {
    var count: Int { get }
    var selectedItems: Set<AnyHashable> { get }
    var handler: ItemsCollectionViewHandler? { get set }

    func object(at index: Int) -> ItemsTableViewObject?
    /// Stable identifier of the object at given index, used to find the object again after the list changes.
    func identifier(at index: Int) -> AnyHashable?
    /// Current index of the object with given identifier.
    func index(of identifier: AnyHashable) -> Int?
    /// Current index of the row of the item with given key that isn't under an expanded item.
    func index(ofItemWithKey key: String) -> Int?
    func cellData(at index: Int) -> ItemsListCellData?
    func isSelected(at index: Int) -> Bool
    func tapAction(for indexPath: IndexPath) -> ItemsCollectionViewHandler.TapAction?
    func createTrailingCellActions(at index: Int) -> [ItemAction]?
    func createContextMenuActions(at index: Int) -> [ItemAction]
    /// Shows or hides the children of the item in the row.
    func toggleExpansion(at index: Int)
}

final class ItemsCollectionViewHandler: NSObject {
    enum TapAction {
        case metadata(ItemsTableViewObject)
        case note(ItemsTableViewObject)
        case attachment(attachment: Attachment, parentKey: String?)
        case doi(String, itemKey: String)
        case url(URL, itemKey: String)
        case selectItem(ItemsTableViewObject)
        case deselectItem(ItemsTableViewObject)
    }

    enum DragAndDropAction {
        case moveItems(keys: Set<String>, toKey: String)
        case tagItem(key: String, libraryId: LibraryIdentifier, tags: Set<String>)
    }

    private unowned let collectionView: UICollectionView
    private unowned let delegate: ItemsCollectionViewHandlerDelegate
    private unowned let dataSource: ItemsCollectionViewDataSource
    private unowned let dragDropController: DragDropController?
    private var cellRegistration: UICollectionView.CellRegistration<ItemCell, Int>!

    private var reloadAnimationsDisabled: Bool

    /// Whether the item info is beside the list. A tap on an item then selects it and shows its info, and its attachment or link opens from
    /// the icon at the row's end or with a double tap. Attachments and notes under an expanded item still open with a tap.
    var showsItemDetailBeside = false {
        didSet {
            guard showsItemDetailBeside != oldValue else { return }
            if !showsItemDetailBeside {
                inspectedKey = nil
            }
            // The rows' info buttons and icons change.
            collectionView.reconfigureItems(at: collectionView.indexPathsForVisibleItems)
        }
    }

    /// Whether the person hid the item pane beside the list. A tap on an item then only selects it, for the pane to show when it's
    /// shown again, and the rows get back their info buttons, which show an item's info over the list.
    var isItemPaneHidden = false {
        didSet {
            guard isItemPaneHidden != oldValue else { return }
            collectionView.reconfigureItems(at: collectionView.indexPathsForVisibleItems)
        }
    }

    /// The item whose info is beside the list, whose row stays selected.
    var inspectedKey: String? {
        didSet {
            updateInspectedSelection()
        }
    }

    var isEditing: Bool {
        return collectionView.isEditing
    }

    /// Rows selected in the list.
    var selectedRows: [Int] {
        return (collectionView.indexPathsForSelectedItems ?? []).map({ $0.item }).sorted()
    }

    init(
        collectionView: UICollectionView,
        delegate: ItemsCollectionViewHandlerDelegate,
        dataSource: ItemsCollectionViewDataSource,
        dragDropController: DragDropController?
    ) {
        self.collectionView = collectionView
        self.delegate = delegate
        self.dataSource = dataSource
        self.dragDropController = dragDropController
        reloadAnimationsDisabled = false

        super.init()

        dataSource.handler = self
        setupCollectionView()
    }

    deinit {
        DDLogInfo("ItemsCollectionViewHandler deinitialized")
    }

    // MARK: - Reloads

    func attachmentAccessoriesChanged() {
        // Rows which aren't shown are configured with the new accessories when they appear.
        collectionView.reconfigureItems(at: collectionView.indexPathsForVisibleItems)
    }

    func reloadAll() {
        collectionView.reloadData()
        updateInspectedSelection()
    }

    /// Updates the rows. `deletions` and `modifications` are rows before the update, `insertions` rows after it.
    /// `updateSnapshot` changes the data source to the state after the update. `reconfigurations` are rows after the update which only show something new.
    func reload(
        modifications: [IndexPath],
        insertions: [IndexPath],
        deletions: [IndexPath],
        reconfigurations: [IndexPath] = [],
        updateSnapshot: () -> Void,
        completion: (() -> Void)? = nil
    ) {
        if !delegate.isInViewHierarchy || reloadAnimationsDisabled {
            // If view controller is outside of view hierarchy, performing batch updates with animations is pointless, as nothing would be seen, and can fail.
            // Simple reload will suffice.
            updateSnapshot()
            collectionView.reloadData()
            updateInspectedSelection()
            completion?()
            return
        }

        // Modified rows are reconfigured, not reloaded. A reloaded row gets a new cell, and a tap which is in progress on the old one, e.g. on its
        // disclosure button, is then lost. Rows change all the time during a sync or after their item was read.
        let reconfigured = Self.rowsAfterUpdate(of: modifications, insertions: insertions, deletions: deletions) + reconfigurations
        collectionView.performBatchUpdates({
            updateSnapshot()
            collectionView.deleteItems(at: deletions)
            collectionView.insertItems(at: insertions)
        }, completion: { [weak self] _ in
            self?.updateInspectedSelection()
            completion?()
        })
        let count = collectionView.numberOfItems(inSection: 0)
        let valid = Array(Set(reconfigured.filter({ $0.item < count })))
        if !valid.isEmpty {
            collectionView.reconfigureItems(at: valid)
        }
    }

    /// Rows after an update of `rows` before it, which weren't deleted. `deletions` are rows before the update, `insertions` rows after it.
    static func rowsAfterUpdate(of rows: [IndexPath], insertions: [IndexPath], deletions: [IndexPath]) -> [IndexPath] {
        guard !insertions.isEmpty || !deletions.isEmpty else { return rows }
        let deleted = Set(deletions.map({ $0.item }))
        let sortedDeletions = deleted.sorted()
        let sortedInsertions = insertions.map({ $0.item }).sorted()
        return rows.compactMap { indexPath in
            guard !deleted.contains(indexPath.item) else { return nil }
            var row = indexPath.item - sortedDeletions.prefix(while: { $0 < indexPath.item }).count
            for insertion in sortedInsertions {
                guard insertion <= row else { break }
                row += 1
            }
            return IndexPath(item: row, section: indexPath.section)
        }
    }

    /// Disables batched updates of the list. Instead it just reloads.
    func disableReloadAnimations() {
        reloadAnimationsDisabled = true
    }

    /// Enables batched updates of the list.
    func enableReloadAnimations() {
        reloadAnimationsDisabled = false
    }

    // MARK: - Actions

    /// Resolves the current index path of the object with given identifier, so that actions created earlier apply to the same object even if rows
    /// moved in the meantime (e.g. an item was expanded, or a sync changed the list).
    private func indexPath(for identifier: AnyHashable) -> IndexPath? {
        return dataSource.index(of: identifier).flatMap({ IndexPath(item: $0, section: 0) })
    }

    private func process(action: ItemAction.Kind, for identifier: AnyHashable, contextualActionCompletion: ItemContextualActionCompletion?) {
        guard let indexPath = indexPath(for: identifier) else {
            contextualActionCompletion?(false)
            return
        }
        delegate.process(action: action, at: indexPath, contextualActionCompletion: contextualActionCompletion)
    }

    private func createContextMenu(for identifier: AnyHashable) -> UIMenu? {
        guard let indexPath = indexPath(for: identifier) else { return nil }
        var children: [UIMenuElement] = []
        // Citation commands are grouped in a Cite submenu, where the first of them would be
        var citeActions: [UIMenuElement] = []
        var citeIndex: Int?
        for action in dataSource.createContextMenuActions(at: indexPath.item) {
            let element = UIAction(title: action.title, image: action.image, attributes: (action.isDestructive ? .destructive : [])) { [weak self] _ in
                self?.process(action: action.type, for: identifier, contextualActionCompletion: nil)
            }
            // Export joins the Cite submenu only when there is one; notes have it on its own.
            if ItemAction.citationKinds.contains(action.type) && (action.type != .export || citeIndex != nil) {
                citeIndex = citeIndex ?? children.count
                citeActions.append(element)
            } else {
                children.append(element)
            }
        }
        if let citeIndex {
            children.insert(ItemAction.citeMenu(children: citeActions), at: citeIndex)
        }
        return UIMenu(title: "", children: children)
    }

    private func createSwipeConfiguration(from itemActions: [ItemAction], for identifier: AnyHashable) -> UISwipeActionsConfiguration? {
        guard !collectionView.isEditing && delegate.library.metadataEditable else { return nil }
        let actions = itemActions.map({ action -> UIContextualAction in
            let contextualAction = UIContextualAction(style: (action.isDestructive ? .destructive : .normal), title: action.title, handler: { [weak self] _, _, completion in
                guard let self else {
                    completion(false)
                    return
                }
                process(action: action.type, for: identifier, contextualActionCompletion: completion)
            })
            contextualAction.image = action.image
            switch action.type {
            case .delete, .trash:
                contextualAction.backgroundColor = .systemRed

            case .duplicate, .restore:
                contextualAction.backgroundColor = .systemBlue

            case .addToCollection, .createParent, .retrieveMetadata, .getStructuredText:
                contextualAction.backgroundColor = .systemOrange

            case .removeFromCollection, .removeFromRecentlyRead:
                contextualAction.backgroundColor = .systemPurple

            case .sort, .filter, .copyCitation, .copyBibliography, .citeWithPage, .createBibliography, .share, .download, .removeDownload, .debugReader, .export, .copyNotes, .generateReport:
                break
            }
            return contextualAction
        })
        return UISwipeActionsConfiguration(actions: actions)
    }

    func sourceItemForCell(for key: String) -> UIPopoverPresentationControllerSourceItem {
        return visibleCell(for: key) ?? collectionView
    }

    private func visibleCell(for key: String) -> ItemCell? {
        return collectionView.visibleCells.first(where: { ($0 as? ItemCell)?.key == key }) as? ItemCell
    }

    func set(editing: Bool, animated: Bool) {
        guard collectionView.isEditing != editing else { return }
        // Unlike a table view, a collection view keeps its selection when editing starts and ends.
        // Selecting starts with no rows selected, and afterwards the row whose info is beside the list is selected again.
        deselectAll()
        collectionView.isEditing = editing
        if !editing {
            updateInspectedSelection()
        }
    }

    func updateCell(key: String, withAccessory accessory: ItemCellModel.Accessory?) {
        visibleCell(for: key)?.set(accessory: accessory)
    }

    func updateCell(key: String, withSubtitle subtitle: ItemCellModel.Subtitle?) {
        visibleCell(for: key)?.set(subtitle: subtitle)
    }

    func performTapAction(forIndexPath indexPath: IndexPath) {
        guard var action = dataSource.tapAction(for: indexPath) else {
            collectionView.deselectItem(at: indexPath, animated: true)
            updateInspectedSelection()
            return
        }
        if let object = objectSelectedForItemDetail(at: indexPath) {
            switch action {
            case .attachment, .doi, .url:
                action = .metadata(object)

            case .metadata, .note, .selectItem, .deselectItem:
                break
            }
        }
        switch action {
        case .metadata(let object) where showsItemDetailBeside && isItemPaneHidden && !collectionView.isEditing:
            // The row stays selected, for the item pane to show it when it's shown again.
            inspectedKey = object.key
            return

        case .metadata where showsItemDetailBeside && !collectionView.isEditing:
            // The row stays selected while its info is shown.
            break

        case .attachment, .doi, .metadata, .note, .url:
            collectionView.deselectItem(at: indexPath, animated: true)
            updateInspectedSelection()

        case .selectItem:
            break

        case .deselectItem: // this should never happen
            DDLogError("ItemsCollectionViewHandler: deselect item action called in didSelectItemAt")
            return
        }
        delegate.process(tapAction: action)
    }

    /// Opens the attachment or the link of the row's item, or the item's info when it has neither.
    func performOpenAction(forIndexPath indexPath: IndexPath) {
        guard !collectionView.isEditing, let action = dataSource.tapAction(for: indexPath) else { return }
        delegate.process(tapAction: action)
    }

    /// The item of the row, when a tap on the row selects it to show its info beside the list instead of opening it.
    private func objectSelectedForItemDetail(at indexPath: IndexPath) -> ItemsTableViewObject? {
        guard showsItemDetailBeside,
              !collectionView.isEditing,
              let data = dataSource.cellData(at: indexPath.item),
              !data.isChild,
              let object = dataSource.object(at: indexPath.item),
              !object.isNote
        else { return nil }
        return object
    }

    /// Selects the row of the item whose info is beside the list, and only that one.
    func updateInspectedSelection() {
        guard !collectionView.isEditing else { return }
        guard showsItemDetailBeside, let inspectedKey else {
            deselectAll()
            return
        }
        // The row is found in the data, not among the rows on screen: the list may not be laid out yet, e.g. while it's covered by the item info
        // shown over it or when the split view just expanded.
        let inspectedIndexPath = dataSource.index(ofItemWithKey: inspectedKey)
            .flatMap({ $0 < collectionView.numberOfItems(inSection: 0) ? IndexPath(item: $0, section: 0) : nil })
        for indexPath in collectionView.indexPathsForSelectedItems ?? [] where indexPath != inspectedIndexPath {
            collectionView.deselectItem(at: indexPath, animated: false)
        }
        guard let inspectedIndexPath else { return }
        let isSelected = collectionView.indexPathsForSelectedItems?.contains(inspectedIndexPath) ?? false
        // A row reloaded while the list was covered, e.g. by the reader, can be selected in the list but not look it.
        if isSelected && collectionView.cellForItem(at: inspectedIndexPath)?.isSelected == false {
            collectionView.deselectItem(at: inspectedIndexPath, animated: false)
            collectionView.selectItem(at: inspectedIndexPath, animated: false, scrollPosition: [])
        } else if !isSelected {
            collectionView.selectItem(at: inspectedIndexPath, animated: false, scrollPosition: [])
        }
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              let indexPath = collectionView.indexPathForItem(at: recognizer.location(in: collectionView)),
              objectSelectedForItemDetail(at: indexPath) != nil
        else { return }
        performOpenAction(forIndexPath: indexPath)
    }

    /// Selects the rows of the selected items.
    func selectAll() {
        for row in 0..<dataSource.count where dataSource.isSelected(at: row) {
            collectionView.selectItem(at: IndexPath(item: row, section: 0), animated: false, scrollPosition: [])
        }
    }

    func deselectAll() {
        collectionView.indexPathsForSelectedItems?.forEach({ indexPath in
            collectionView.deselectItem(at: indexPath, animated: false)
        })
    }

    /// Shows or hides the children of the item in the row.
    func toggleExpansion(at row: Int) {
        dataSource.toggleExpansion(at: row)
    }

    // MARK: - Setups

    private func setupCollectionView() {
        var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
        configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            // Accessibility can ask for swipe actions while batch updates are in progress. UIKit then can't resolve the cell's index path and passes
            // an empty one, whose `item` traps.
            guard let self, indexPath.count == 2, let identifier = dataSource.identifier(at: indexPath.item) else { return nil }
            return dataSource.createTrailingCellActions(at: indexPath.item).flatMap({ self.createSwipeConfiguration(from: $0, for: identifier) })
        }
        collectionView.collectionViewLayout = UICollectionViewCompositionalLayout.list(using: configuration)
        collectionView.delegate = self
        collectionView.dataSource = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.allowsMultipleSelectionDuringEditing = true
        // keyboardDismissMode is device based, regardless of horizontal size class.
        collectionView.keyboardDismissMode = collectionView.traitCollection.userInterfaceIdiom == .phone ? .interactive : .none
        collectionView.shouldGroupAccessibilityChildren = true
        // With the item info beside the list, a tap selects an item and a double tap opens it.
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delaysTouchesEnded = false
        collectionView.addGestureRecognizer(doubleTap)

        cellRegistration = UICollectionView.CellRegistration<ItemCell, Int> { [weak self] cell, _, row in
            guard let self, let data = dataSource.cellData(at: row) else {
                DDLogError("ItemsCollectionViewHandler: row \(row) out of bounds (\(self?.dataSource.count ?? 0))")
                return
            }
            cell.set(item: data.model, disclosure: data.disclosure, isChild: data.isChild)
            cell.toggleExpansion = { [weak self, weak cell] in
                guard let self, let cell, let indexPath = collectionView.indexPath(for: cell) else { return }
                toggleExpansion(at: indexPath.item)
            }

            var accessories: [UICellAccessory] = [.multiselect(displayed: .whenEditing)]
            if let disclosure = cell.disclosureAccessory {
                accessories.append(disclosure)
            }
            // With the item info beside the list a tap on a row shows it, so the rows need no info button, unless the pane is hidden.
            if data.model.hasDetailButton && (!showsItemDetailBeside || isItemPaneHidden) {
                accessories.append(.detail(displayed: .whenNotEditing, actionHandler: { [weak self, weak cell] in
                    guard let self, let cell, let indexPath = collectionView.indexPath(for: cell), let object = dataSource.object(at: indexPath.item) else { return }
                    delegate.process(tapAction: object.isNote ? .note(object) : .metadata(object))
                }))
            }
            cell.accessories = accessories

            var openActions = [UIAccessibilityCustomAction(name: L10n.Accessibility.Items.openItem, actionHandler: { [weak self, weak cell] _ in
                guard let self, let cell, let indexPath = collectionView.indexPath(for: cell), let action = dataSource.tapAction(for: indexPath) else { return false }
                switch action {
                case .selectItem, .deselectItem:
                    // In editing mode VoiceOver selects a row by double tapping it. Here the row's selection wouldn't change, so the view model would get out of sync.
                    return false

                case .attachment, .doi, .metadata, .note, .url:
                    performTapAction(forIndexPath: indexPath)
                    return true
                }
            })]
            if data.model.accessory != nil, objectSelectedForItemDetail(at: IndexPath(item: row, section: 0)) != nil {
                let open: () -> Void = { [weak self, weak cell] in
                    guard let self, let cell, let indexPath = collectionView.indexPath(for: cell) else { return }
                    performOpenAction(forIndexPath: indexPath)
                }
                cell.openAccessory = open
                openActions.append(UIAccessibilityCustomAction(name: L10n.Accessibility.Items.openAttachment, actionHandler: { _ in
                    open()
                    return true
                }))
            } else {
                cell.openAccessory = nil
            }
            cell.set(openActions: openActions)
        }
    }
}

extension ItemsCollectionViewHandler: UICollectionViewDataSource {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        return 1
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return dataSource.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        return collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: indexPath.item)
    }
}

extension ItemsCollectionViewHandler: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        performTapAction(forIndexPath: indexPath)
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        guard collectionView.isEditing, let object = dataSource.object(at: indexPath.item) else { return }
        delegate.process(tapAction: .deselectItem(object))
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        // Rows are reloaded without their selection, so a row shows whether its item is selected when it appears.
        let isSelected: Bool
        if collectionView.isEditing {
            isSelected = dataSource.isSelected(at: indexPath.item)
        } else if showsItemDetailBeside, let inspectedKey {
            isSelected = (cell as? ItemCell)?.key == inspectedKey
        } else {
            return
        }
        guard cell.isSelected != isSelected else { return }
        if isSelected {
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        } else {
            collectionView.deselectItem(at: indexPath, animated: false)
        }
    }

    func collectionView(_ collectionView: UICollectionView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        return collectionView.isEditing
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard !collectionView.isEditing, let indexPath = indexPaths.first, indexPath.count == 2, let identifier = dataSource.identifier(at: indexPath.item) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ -> UIMenu? in
            return self?.createContextMenu(for: identifier)
        }
    }
}

extension ItemsCollectionViewHandler: UICollectionViewDragDelegate {
    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let dragDropController, let item = dataSource.object(at: indexPath.item) as? RItem else { return [] }
        let localContext = (session.localContext as? DragDropController.LocalContext) ?? dragDropController.startContext(libraryIdentifier: item.libraryIdentifier)
        session.localContext = localContext
        guard localContext.addToContext(item: item) else { return [] }
        return [dragDropController.dragItem(from: item, localContext: localContext)]
    }

    func collectionView(_ collectionView: UICollectionView, itemsForAddingTo session: any UIDragSession, at indexPath: IndexPath, point: CGPoint) -> [UIDragItem] {
        guard let dragDropController,
              let item = dataSource.object(at: indexPath.item) as? RItem,
              let localContext = session.localContext as? DragDropController.LocalContext,
              localContext.addToContext(item: item)
        else { return [] }
        return [dragDropController.dragItem(from: item, localContext: localContext)]
    }
}

extension ItemsCollectionViewHandler: UICollectionViewDropDelegate {
    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let indexPath = coordinator.destinationIndexPath, let object = dataSource.object(at: indexPath.item) else { return }
        switch coordinator.proposal.operation {
        case .copy:
            let key = object.key
            guard let localContext = coordinator.session.localDragSession?.localContext as? DragDropController.LocalContext, !localContext.keys.isEmpty else { break }
            delegate.process(dragAndDropAction: .moveItems(keys: localContext.keys, toKey: key))

        default:
            break
        }
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        let library = delegate.library
        guard library.metadataEditable,
              let localContext = session.localDragSession?.localContext as? DragDropController.LocalContext,
              localContext.libraryIdentifier == library.identifier,
              !localContext.keys.isEmpty,
              let destinationIndexPath,
              destinationIndexPath.item < dataSource.count,
              let object = dataSource.object(at: destinationIndexPath.item),
              !object.isNote,
              !object.isAttachment,
              !localContext.keys.contains(object.key),
              !session.items.compactMap({ $0.localObject as? RItem }).contains(where: { $0.rawType != ItemTypes.attachment && $0.rawType != ItemTypes.note })
        else { return UICollectionViewDropProposal(operation: .forbidden) }
        return UICollectionViewDropProposal(operation: .copy, intent: .insertIntoDestinationIndexPath)
    }
}
