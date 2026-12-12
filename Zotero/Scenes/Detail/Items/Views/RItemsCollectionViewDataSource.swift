//
//  RItemsCollectionViewDataSource.swift
//  Zotero
//
//  Created by Michal Rentka on 19.09.2024.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RealmSwift

extension RItem: ItemsTableViewObject {
    var libraryIdentifier: LibraryIdentifier {
        return libraryId ?? .custom(.myLibrary)
    }

    var isNote: Bool {
        switch rawType {
        case ItemTypes.note:
            return true

        default:
            return false
        }
    }

    var isAttachment: Bool {
        switch rawType {
        case ItemTypes.attachment:
            return true

        default:
            return false
        }
    }
}

/// The rows of the items list: the items of the results, each followed by its attachments and notes when it's expanded, as on desktop.
///
/// Only expanded items are stored, so the rows of a list of any size are found from the few expanded items, without reading the results.
struct ItemsListRows {
    struct Expansion {
        /// Index of the expanded item in the results.
        var index: Int
        let key: String
        let children: [RItem]
    }

    enum Row {
        case item(index: Int)
        case child(expansion: Int, child: Int)
    }

    let itemCount: Int
    /// Sorted by `index`.
    private(set) var expansions: [Expansion]
    /// The number of child rows before each expansion.
    private var childRowsBefore: [Int]

    var count: Int {
        guard let last = expansions.last, let before = childRowsBefore.last else { return itemCount }
        return itemCount + before + last.children.count
    }

    init(itemCount: Int = 0, expansions: [Expansion] = []) {
        self.itemCount = itemCount
        self.expansions = expansions.sorted(by: { $0.index < $1.index })
        childRowsBefore = []
        recount()
    }

    private mutating func recount() {
        var total = 0
        childRowsBefore = expansions.map({ expansion in
            defer { total += expansion.children.count }
            return total
        })
    }

    mutating func insert(_ expansion: Expansion) {
        let position = expansions.firstIndex(where: { $0.index > expansion.index }) ?? expansions.count
        expansions.insert(expansion, at: position)
        recount()
    }

    mutating func removeExpansion(at position: Int) {
        expansions.remove(at: position)
        recount()
    }

    /// Position in `expansions` of the item at `index` of the results, if it's expanded.
    func expansionPosition(forItemAt index: Int) -> Int? {
        var low = 0
        var high = expansions.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let middleIndex = expansions[middle].index
            if middleIndex == index {
                return middle
            } else if middleIndex < index {
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return nil
    }

    /// The row of the item at `index` of the results.
    func row(ofItemAt index: Int) -> Int {
        // The last expansion before the item
        var low = 0
        var high = expansions.count - 1
        var found = -1
        while low <= high {
            let middle = (low + high) / 2
            if expansions[middle].index < index {
                found = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        guard found >= 0 else { return index }
        return index + childRowsBefore[found] + expansions[found].children.count
    }

    func parentRow(ofExpansionAt position: Int) -> Int {
        return expansions[position].index + childRowsBefore[position]
    }

    func childRows(ofExpansionAt position: Int) -> Range<Int> {
        let start = parentRow(ofExpansionAt: position) + 1
        return start..<(start + expansions[position].children.count)
    }

    func row(at row: Int) -> Row? {
        guard row >= 0 && row < count else { return nil }
        // The last expansion whose item's row isn't after `row`
        var low = 0
        var high = expansions.count - 1
        var found = -1
        while low <= high {
            let middle = (low + high) / 2
            if parentRow(ofExpansionAt: middle) <= row {
                found = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        guard found >= 0 else { return .item(index: row) }
        let parentRow = parentRow(ofExpansionAt: found)
        if row == parentRow {
            return .item(index: expansions[found].index)
        }
        let child = row - parentRow - 1
        if child < expansions[found].children.count {
            return .child(expansion: found, child: child)
        }
        return .item(index: row - childRowsBefore[found] - expansions[found].children.count)
    }
}

final class RItemsCollectionViewDataSource: NSObject {
    /// Attachments and notes shown under their parents, as desktop does.
    private static let childrenPredicate = NSPredicate(
        format: "rawType IN %@ AND trash = false AND deleted = false AND syncState != %d",
        [ItemTypes.attachment, ItemTypes.note],
        ObjectSyncState.dirty.rawValue
    )
    /// Above this many expanded items, they're found by reading the results once rather than by a query for each.
    private static let expansionQueryLimit = 20

    private unowned let viewModel: ViewModel<ItemsActionHandler>
    private unowned let schemaController: SchemaController
    private weak var fileDownloader: AttachmentDownloader?
    private weak var recognizerController: RecognizerController?

    private var snapshot: Results<RItem>?
    private var rows: ItemsListRows
    /// Items whose children are shown. An item stays expanded when it leaves the list, e.g. during a search, so it's expanded when it's back.
    private var expandedKeys: Set<String>
    weak var handler: ItemsCollectionViewHandler?

    init(viewModel: ViewModel<ItemsActionHandler>, fileDownloader: AttachmentDownloader?, recognizerController: RecognizerController?, schemaController: SchemaController) {
        self.viewModel = viewModel
        self.fileDownloader = fileDownloader
        self.recognizerController = recognizerController
        self.schemaController = schemaController
        rows = ItemsListRows()
        expandedKeys = []
    }

    /// The number of items in the list, without their children.
    var itemCount: Int {
        return rows.itemCount
    }

    func apply(snapshot: Results<RItem>) {
        self.snapshot = snapshot
        rows = createRows(for: snapshot)
        handler?.reloadAll()
    }

    /// Applies changes of the results. `deletions` and `modifications` are indices of the previous results, `insertions` of the new ones.
    func apply(snapshot: Results<RItem>, modifications: [Int], insertions: [Int], deletions: [Int], completion: (() -> Void)? = nil) {
        guard let handler else { return }

        let oldRows = rows
        let deleted = Set(deletions)
        let modified = Set(modifications)
        let sortedDeletions = deletions.sorted()
        let sortedInsertions = insertions.sorted()

        var rowDeletions: [Int] = []
        var rowModifications: [Int] = []
        var newExpansions: [ItemsListRows.Expansion] = []
        // Items whose children are inserted after the update
        var expandedInsertions: [Int] = []
        // Children which were shown before the update
        var hiddenChildKeys: Set<String> = []

        for index in deletions {
            rowDeletions.append(oldRows.row(ofItemAt: index))
            if let position = oldRows.expansionPosition(forItemAt: index) {
                rowDeletions.append(contentsOf: oldRows.childRows(ofExpansionAt: position))
                hiddenChildKeys.formUnion(oldRows.expansions[position].children.map({ $0.key }))
            }
        }
        for index in modifications where !deleted.contains(index) {
            rowModifications.append(oldRows.row(ofItemAt: index))
        }

        for (position, expansion) in oldRows.expansions.enumerated() where !deleted.contains(expansion.index) {
            let index = newIndex(of: expansion.index, sortedDeletions: sortedDeletions, sortedInsertions: sortedInsertions)
            guard index < snapshot.count, snapshot[index].key == expansion.key else {
                // The changes don't match the rows, so everything is reloaded.
                DDLogError("RItemsCollectionViewDataSource: expanded item \(expansion.key) not found after update")
                reloadAll(snapshot: snapshot, completion: completion)
                return
            }
            let children = children(of: snapshot[index])
            let oldKeys = expansion.children.map({ $0.key })
            if children.map({ $0.key }) == oldKeys {
                if modified.contains(expansion.index) {
                    // The children may have changed, e.g. a title.
                    rowModifications.append(contentsOf: oldRows.childRows(ofExpansionAt: position))
                }
                newExpansions.append(.init(index: index, key: expansion.key, children: children))
                continue
            }
            // Children were added or removed, so they're replaced.
            rowDeletions.append(contentsOf: oldRows.childRows(ofExpansionAt: position))
            hiddenChildKeys.formUnion(oldKeys)
            if !modified.contains(expansion.index) {
                // The item shows whether it has children
                rowModifications.append(oldRows.row(ofItemAt: expansion.index))
            }
            if !children.isEmpty {
                newExpansions.append(.init(index: index, key: expansion.key, children: children))
                expandedInsertions.append(index)
            }
        }

        for index in insertions where index < snapshot.count {
            let item = snapshot[index]
            guard expandedKeys.contains(item.key) else { continue }
            let children = children(of: item)
            guard !children.isEmpty else { continue }
            newExpansions.append(.init(index: index, key: item.key, children: children))
            expandedInsertions.append(index)
        }

        let newRows = ItemsListRows(itemCount: snapshot.count, expansions: newExpansions)
        var rowInsertions = insertions.map({ newRows.row(ofItemAt: $0) })
        for index in expandedInsertions {
            guard let position = newRows.expansionPosition(forItemAt: index) else { continue }
            rowInsertions.append(contentsOf: newRows.childRows(ofExpansionAt: position))
        }

        guard oldRows.count - rowDeletions.count + rowInsertions.count == newRows.count else {
            DDLogError("RItemsCollectionViewDataSource: row changes don't add up (\(oldRows.count) - \(rowDeletions.count) + \(rowInsertions.count) != \(newRows.count))")
            reloadAll(snapshot: snapshot, completion: completion)
            return
        }

        handler.reload(
            modifications: rowModifications.map({ IndexPath(item: $0, section: 0) }),
            insertions: rowInsertions.map({ IndexPath(item: $0, section: 0) }),
            deletions: rowDeletions.map({ IndexPath(item: $0, section: 0) }),
            updateSnapshot: {
                self.snapshot = snapshot
                self.rows = newRows
            },
            completion: completion
        )
        deselectHidden(childKeys: hiddenChildKeys)

        func reloadAll(snapshot: Results<RItem>, completion: (() -> Void)?) {
            self.snapshot = snapshot
            rows = createRows(for: snapshot)
            handler.reloadAll()
            completion?()
        }
    }

    /// Index after the update of the item at `index` before it, which wasn't deleted.
    private func newIndex(of index: Int, sortedDeletions: [Int], sortedInsertions: [Int]) -> Int {
        var low = 0
        var high = sortedDeletions.count
        while low < high {
            let middle = (low + high) / 2
            if sortedDeletions[middle] < index {
                low = middle + 1
            } else {
                high = middle
            }
        }
        var newIndex = index - low
        for insertion in sortedInsertions {
            guard insertion <= newIndex else { break }
            newIndex += 1
        }
        return newIndex
    }

    private func createRows(for snapshot: Results<RItem>) -> ItemsListRows {
        guard !expandedKeys.isEmpty else { return ItemsListRows(itemCount: snapshot.count) }
        var expansions: [ItemsListRows.Expansion] = []
        if expandedKeys.count <= Self.expansionQueryLimit {
            for key in expandedKeys {
                guard let index = snapshot.index(matching: NSPredicate(format: "key = %@", key)) else { continue }
                let children = children(of: snapshot[index])
                guard !children.isEmpty else { continue }
                expansions.append(.init(index: index, key: key, children: children))
            }
        } else {
            for (index, item) in snapshot.enumerated() where expandedKeys.contains(item.key) {
                let children = children(of: item)
                guard !children.isEmpty else { continue }
                expansions.append(.init(index: index, key: item.key, children: children))
            }
        }
        return ItemsListRows(itemCount: snapshot.count, expansions: expansions)
    }

    /// The attachments and notes of `item`, in the order of the list where it makes sense for them, by title otherwise, as on desktop.
    private func children(of item: RItem) -> [RItem] {
        let children = item.children.filter(Self.childrenPredicate)
        let sortType = viewModel.state.sortType
        switch sortType.field {
        case .dateAdded:
            return Array(children.sorted(by: [SortDescriptor(keyPath: "dateAdded", ascending: sortType.ascending), SortDescriptor(keyPath: "sortTitle")]))

        case .dateModified:
            return Array(children.sorted(by: [SortDescriptor(keyPath: "dateModified", ascending: sortType.ascending), SortDescriptor(keyPath: "sortTitle")]))

        case .creator, .date, .itemType, .publicationTitle, .publisher, .title, .year:
            return Array(children.sorted(by: [SortDescriptor(keyPath: "sortTitle"), SortDescriptor(keyPath: "dateAdded")]))
        }
    }

    private func hasChildren(_ item: RItem) -> Bool {
        return !item.children.filter(Self.childrenPredicate).isEmpty
    }

    /// Selected attachments and notes which are no longer shown are deselected, as on desktop.
    private func deselectHidden(childKeys: Set<String>) {
        guard viewModel.state.isEditing, !childKeys.isEmpty else { return }
        let shown = Set(rows.expansions.flatMap({ $0.children.map({ $0.key }) }))
        for key in childKeys.subtracting(shown) where viewModel.state.selectedItems.contains(key) {
            viewModel.process(action: .deselectItem(key))
        }
    }

    private func accessory(forKey key: String) -> ItemAccessory? {
        return viewModel.state.itemAccessories[key]
    }

    /// Whether the item with `key` is an attachment or a note shown under its parent.
    private func isShownAsChild(key: String) -> Bool {
        return rows.expansions.contains(where: { $0.children.contains(where: { $0.key == key }) })
    }

    /// `keys` without attachments and notes shown under their parents, which can't be in collections.
    func keysWithoutChildren(_ keys: Set<String>) -> Set<String> {
        guard !rows.expansions.isEmpty else { return keys }
        return keys.filter({ !isShownAsChild(key: $0) })
    }
}

extension RItemsCollectionViewDataSource: ItemsCollectionViewDataSource {
    var count: Int {
        return rows.count
    }

    var selectedItems: Set<AnyHashable> {
        return viewModel.state.selectedItems
    }

    func object(at index: Int) -> ItemsTableViewObject? {
        return item(at: index)
    }

    /// A child row is identified with its parent, because an item can be both in the results and shown under its expanded parent.
    private struct RowIdentifier: Hashable {
        let key: String
        let parentKey: String?
    }

    func identifier(at index: Int) -> AnyHashable? {
        guard let snapshot, let row = rows.row(at: index) else { return nil }
        switch row {
        case .item(let index):
            guard index < snapshot.count else { return nil }
            return RowIdentifier(key: snapshot[index].key, parentKey: nil)

        case .child(let expansion, let child):
            let expansion = rows.expansions[expansion]
            let item = expansion.children[child]
            guard !item.isInvalidated else { return nil }
            return RowIdentifier(key: item.key, parentKey: expansion.key)
        }
    }

    func index(of identifier: AnyHashable) -> Int? {
        guard let identifier = identifier as? RowIdentifier, snapshot != nil else { return nil }
        if let parentKey = identifier.parentKey {
            guard let position = rows.expansions.firstIndex(where: { $0.key == parentKey }),
                  let child = rows.expansions[position].children.firstIndex(where: { !$0.isInvalidated && $0.key == identifier.key })
            else { return nil }
            return rows.childRows(ofExpansionAt: position).lowerBound + child
        }
        return index(ofItemWithKey: identifier.key)
    }

    func index(ofItemWithKey key: String) -> Int? {
        guard let index = snapshot?.index(matching: NSPredicate(format: "key = %@", key)) else { return nil }
        return rows.row(ofItemAt: index)
    }

    private func item(at index: Int) -> RItem? {
        guard let snapshot, let row = rows.row(at: index) else { return nil }
        switch row {
        case .item(let index):
            guard index < snapshot.count else { return nil }
            return snapshot[index]

        case .child(let expansion, let child):
            return rows.expansions[expansion].children[child]
        }
    }

    func isSelected(at index: Int) -> Bool {
        guard let key = item(at: index)?.key else { return false }
        return viewModel.state.selectedItems.contains(key)
    }

    /// Returns `keys` in the order the list shows them, for citations and bibliographies that follow the user's order.
    /// Keys that aren't in the list (e.g. hidden by a search) go last.
    func orderedKeys(_ keys: Set<String>) -> [String] {
        guard keys.count > 1, let snapshot else { return Array(keys) }
        var ordered: [String] = []
        ordered.reserveCapacity(keys.count)
        var expansionsByIndex: [Int: ItemsListRows.Expansion] = [:]
        for expansion in rows.expansions {
            expansionsByIndex[expansion.index] = expansion
        }
        for (index, item) in snapshot.enumerated() {
            if keys.contains(item.key) {
                ordered.append(item.key)
            }
            if let expansion = expansionsByIndex[index] {
                ordered.append(contentsOf: expansion.children.map({ $0.key }).filter({ keys.contains($0) }))
            }
            if ordered.count == keys.count { break }
        }
        if ordered.count < keys.count {
            ordered.append(contentsOf: keys.subtracting(ordered).sorted())
        }
        return ordered
    }

    func tapAction(for indexPath: IndexPath) -> ItemsCollectionViewHandler.TapAction? {
        guard let item = item(at: indexPath.item) else { return nil }

        if viewModel.state.isEditing {
            return .selectItem(item)
        }

        // Create and cache attachment if needed
        viewModel.process(action: .cacheItemAccessory(item: item))
        guard let accessory = accessory(forKey: item.key) else {
            switch item.rawType {
            case ItemTypes.note:
                return .note(item)

            default:
                return .metadata(item)
            }
        }

        switch accessory {
        case .attachment(let attachment, let parentKey):
            return .attachment(attachment: attachment, parentKey: parentKey)

        case .doi(let doi):
            return .doi(doi, itemKey: item.key)

        case .url(let url):
            return .url(url, itemKey: item.key)
        }
    }

    func createTrailingCellActions(at index: Int) -> [ItemAction]? {
        guard let item = item(at: index) else { return nil }
        // Attachments and notes of an item aren't in collections themselves.
        guard item.parent == nil else { return [ItemAction(type: .trash)] }
        var trailingActions: [ItemAction] = [ItemAction(type: .trash), ItemAction(type: .addToCollection)]
        // Allow removing from collection only if item is in current collection. This can happen when "Show items from subcollection" is enabled.
        if let key = viewModel.state.collection.identifier.key, item.collections.filter(.key(key)).first != nil {
            trailingActions.insert(ItemAction(type: .removeFromCollection), at: 1)
        } else if case .custom(.recentlyRead) = viewModel.state.collection.identifier {
            trailingActions.insert(ItemAction(type: .removeFromRecentlyRead), at: 1)
        }
        return trailingActions
    }

    func createContextMenuActions(at index: Int) -> [ItemAction] {
        guard let item = item(at: index) else { return [] }

        var actions: [ItemAction] = []

        // Add citation for valid types
        if !CitationController.invalidItemTypes.contains(item.rawType) {
            actions.append(contentsOf: ItemAction.citeMenuKinds.map({ ItemAction(type: $0) }))
        } else {
            // Notes are copied in the note format, and exported with the note formats, as on desktop.
            if item.rawType == ItemTypes.note {
                actions.append(ItemAction(type: .copyNotes))
            }
            actions.append(ItemAction(type: .export))
        }

        viewModel.process(action: .cacheItemAccessory(item: item))
        let attachment = accessory(forKey: item.key)?.attachment
        let location = attachment?.location

        // Add parent creation for standalone attachments
        if item.rawType == ItemTypes.attachment && item.parent == nil {
            if RecognizerController.canRecognize(contentType: attachment?.file?.mimeType) {
                switch location {
                case .local, .localAndChangedRemotely, .remote, .remoteMissing:
                    actions.append(ItemAction(type: .retrieveMetadata))

                case .none:
                    break
                }
            }
            actions.append(ItemAction(type: .createParent))
        }

        // Add download/remove downloaded option for attachments
        switch location {
        case .local:
            actions.append(ItemAction(type: .removeDownload))

        case .remote:
            actions.append(ItemAction(type: .download))

        case .localAndChangedRemotely:
            actions.append(ItemAction(type: .download))
            actions.append(ItemAction(type: .removeDownload))

        case .none, .remoteMissing:
            break
        }

        if FeatureGates.enabled.contains(.documentWorkerDebugging), attachment?.supportsStructuredDocumentTextExtraction == true {
            actions.append(ItemAction(type: .getStructuredText))
        }

        if viewModel.state.library.metadataEditable {
            // Attachments and notes of an item aren't in collections themselves.
            if item.parent == nil {
                actions.append(ItemAction(type: .addToCollection))
            }

            // Add removing from collection only if item is in current collection.
            if let key = viewModel.state.collection.identifier.key, item.collections.filter(.key(key)).first != nil {
                actions.append(ItemAction(type: .removeFromCollection))
            }

            if item.rawType != ItemTypes.note && item.rawType != ItemTypes.attachment {
                actions.append(ItemAction(type: .duplicate))
            }
            actions.append(ItemAction(type: .trash))
        }

        if case .custom(.recentlyRead) = viewModel.state.collection.identifier, item.parent == nil {
            let index = actions.last?.type == .trash ? actions.count - 1 : actions.count
            actions.insert(ItemAction(type: .removeFromRecentlyRead), at: index)
        }

        #if DEBUG
        if let attachment, case .file(_, let contentType, _, _, _) = attachment.type, contentType == "application/epub+zip" || contentType == "text/html" {
            actions.append(ItemAction(type: .debugReader))
        }
        #endif

        return actions
    }

    func toggleExpansion(at index: Int) {
        guard let handler, let snapshot, case .item(let itemIndex) = rows.row(at: index), itemIndex < snapshot.count else { return }
        let item = snapshot[itemIndex]
        var newRows = rows

        if let position = rows.expansionPosition(forItemAt: itemIndex) {
            let childRows = rows.childRows(ofExpansionAt: position)
            let childKeys = Set(rows.expansions[position].children.map({ $0.key }))
            expandedKeys.remove(item.key)
            newRows.removeExpansion(at: position)
            handler.reload(
                modifications: [],
                insertions: [],
                deletions: childRows.map({ IndexPath(item: $0, section: 0) }),
                reconfigurations: [IndexPath(item: index, section: 0)],
                updateSnapshot: { self.rows = newRows }
            )
            deselectHidden(childKeys: childKeys)
            return
        }

        let children = children(of: item)
        guard !children.isEmpty else { return }
        expandedKeys.insert(item.key)
        newRows.insert(.init(index: itemIndex, key: item.key, children: children))
        guard let position = newRows.expansionPosition(forItemAt: itemIndex) else { return }
        handler.reload(
            modifications: [],
            insertions: newRows.childRows(ofExpansionAt: position).map({ IndexPath(item: $0, section: 0) }),
            deletions: [],
            reconfigurations: [IndexPath(item: index, section: 0)],
            updateSnapshot: { self.rows = newRows }
        )
    }

    func cellData(at index: Int) -> ItemsListCellData? {
        guard let row = rows.row(at: index), let item = item(at: index) else { return nil }
        let disclosure: ItemCell.Disclosure
        let isChild: Bool
        switch row {
        case .item(let itemIndex):
            if rows.expansionPosition(forItemAt: itemIndex) != nil {
                disclosure = .expanded
            } else {
                disclosure = hasChildren(item) ? .collapsed : .space
            }
            isChild = false

        case .child:
            disclosure = .space
            isChild = true
        }
        return ItemsListCellData(model: model(for: item), disclosure: disclosure, isChild: isChild)

        func model(for item: RItem) -> ItemCellModel {
            // Create and cache attachment if needed
            viewModel.process(action: .cacheItemAccessory(item: item))

            let title = createTitleIfNeeded()
            let accessory = accessory(forKey: item.key)
            let typeName = schemaController.localized(itemType: item.rawType) ?? item.rawType
            return ItemCellModel(item: item, typeName: typeName, title: title, accessory: accessory, fileDownloader: fileDownloader, recognizerController: recognizerController)

            func createTitleIfNeeded() -> NSAttributedString {
                if let title = viewModel.state.itemTitles[item.key] {
                    return title
                } else {
                    viewModel.process(action: .cacheItemTitle(key: item.key, title: item.displayTitle))
                    return viewModel.state.itemTitles[item.key, default: NSAttributedString()]
                }
            }
        }
    }
}
