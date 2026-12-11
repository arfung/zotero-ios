//
//  SpotlightIndexer.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

import CocoaLumberjackSwift
import RealmSwift

/// Identifies an item across libraries as the path of its `zotero://select` link, e.g. "library/items/ABCD2345" or "groups/123/items/ABCD2345".
struct ItemLink: Hashable {
    /// "Hisakata et al. (2016)", as the items list shows an item, or the year alone when there are no creators.
    static func creatorsAndYear(creatorSummary: String?, year: Int?) -> String {
        switch (creatorSummary.flatMap({ $0.isEmpty ? nil : $0 }), year) {
        case (let creators?, let year?):
            return "\(creators) (\(year))"

        case (let creators?, nil):
            return creators

        case (nil, let year?):
            return "\(year)"

        case (nil, nil):
            return ""
        }
    }

    let libraryId: LibraryIdentifier
    let key: String

    init(libraryId: LibraryIdentifier, key: String) {
        self.libraryId = libraryId
        self.key = key
    }

    init?(path: String) {
        let parts = path.split(separator: "/").map(String.init)
        switch parts.count {
        case 3 where parts[0] == "library" && parts[1] == "items":
            libraryId = .custom(.myLibrary)
            key = parts[2]

        case 4 where parts[0] == "groups" && parts[2] == "items":
            guard let groupId = Int(parts[1]) else { return nil }
            libraryId = .group(groupId)
            key = parts[3]

        default:
            return nil
        }
    }

    var path: String {
        switch libraryId {
        case .custom:
            return "library/items/\(key)"

        case .group(let groupId):
            return "groups/\(groupId)/items/\(key)"
        }
    }

    /// The link that selects the item in Zotero, which the app opens with `CustomURLController`.
    var selectURL: URL {
        // Keys are alphanumeric, so the path needs no escaping.
        return URL(string: "zotero://select/" + path)!
    }

    init?(selectURL: URL) {
        guard selectURL.scheme == "zotero", selectURL.host == "select" else { return nil }
        self.init(path: selectURL.path)
    }
}

/// Adds the regular items of the user's libraries to Spotlight, so searching for a title, creator, tag or abstract finds them,
/// and tapping a result opens the item. The index is updated after each sync and when the app starts.
final class SpotlightIndexer {
    /// Increased when what is indexed changes, so everything is indexed again.
    private static let indexVersion = 2
    private static let domainIdentifier = "org.zotero.items"
    private static let batchSize = 500

    /// What was last indexed, kept on disk to find items that were removed.
    private struct IndexState: Codable {
        let version: Int
        let lastIndexed: Date
        let identifiers: Set<String>
    }

    private let dbStorage: DbStorage
    private let schemaController: SchemaController
    private let index: CSSearchableIndex
    private let queue: DispatchQueue
    private let stateURL: URL
    private var isUpdating = false
    private var needsUpdate = false
    private var observer: NSObjectProtocol?

    init(dbStorage: DbStorage, schemaController: SchemaController, userId: Int) {
        self.dbStorage = dbStorage
        self.schemaController = schemaController
        index = CSSearchableIndex.default()
        queue = DispatchQueue(label: "org.zotero.SpotlightIndexer.queue", qos: .utility)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        stateURL = support.appendingPathComponent("SpotlightIndex-\(userId).json")

        observer = NotificationCenter.default.addObserver(forName: .showItemsInSpotlightChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if Defaults.shared.showItemsInSpotlight {
                update()
            } else {
                removeAll()
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Indexes items added or changed since the last update and removes items that were deleted or moved to the trash.
    func update() {
        guard Defaults.shared.showItemsInSpotlight, CSSearchableIndex.isIndexingAvailable() else { return }
        queue.async { [weak self] in
            guard let self else { return }
            if isUpdating {
                needsUpdate = true
                return
            }
            isUpdating = true
            performUpdate()
        }
    }

    /// Removes all items from Spotlight, e.g. when the setting is turned off or the user logs out.
    func removeAll(completion: (() -> Void)? = nil) {
        // Holds on to the indexer, which a logout releases right after calling this.
        queue.async { [self] in
            try? FileManager.default.removeItem(at: stateURL)
            index.deleteSearchableItems(withDomainIdentifiers: [Self.domainIdentifier]) { error in
                if let error {
                    DDLogError("SpotlightIndexer: can't remove items - \(error)")
                }
                completion?()
            }
        }
    }

    // MARK: - Indexing

    private func performUpdate() {
        let start = Date()
        let previous = loadState()
        let lastIndexed = previous?.version == Self.indexVersion ? previous?.lastIndexed : nil
        let previousIdentifiers = previous?.identifiers ?? []

        let request = ReadSpotlightItemsDbRequest(
            changedSince: lastIndexed,
            indexedIdentifiers: previousIdentifiers,
            schemaController: schemaController,
            myLibraryName: L10n.Libraries.myLibrary
        )
        let result: ReadSpotlightItemsDbRequest.Response
        do {
            result = try dbStorage.perform(request: request, on: queue, invalidateRealm: true)
        } catch let error {
            DDLogError("SpotlightIndexer: can't read items - \(error)")
            finishUpdate()
            return
        }

        let removed = Array(previousIdentifiers.subtracting(result.identifiers))
        let items = result.changed.map({ $0.searchableItem(domainIdentifier: Self.domainIdentifier) })
        DDLogInfo("SpotlightIndexer: indexing \(items.count) items, removing \(removed.count)")

        let group = DispatchGroup()
        // The index calls back on its own threads.
        let failedLock = NSLock()
        var failed = false
        let markFailed = {
            failedLock.lock()
            failed = true
            failedLock.unlock()
        }
        if !removed.isEmpty {
            group.enter()
            index.deleteSearchableItems(withIdentifiers: removed) { error in
                if let error {
                    DDLogError("SpotlightIndexer: can't remove items - \(error)")
                    markFailed()
                }
                group.leave()
            }
        }
        for batchStart in stride(from: 0, to: items.count, by: Self.batchSize) {
            group.enter()
            let batch = Array(items[batchStart..<min(batchStart + Self.batchSize, items.count)])
            index.indexSearchableItems(batch) { error in
                if let error {
                    DDLogError("SpotlightIndexer: can't index items - \(error)")
                    markFailed()
                }
                group.leave()
            }
        }
        group.notify(queue: queue) { [weak self] in
            guard let self else { return }
            // A failed update is retried in full next time.
            failedLock.lock()
            let succeeded = !failed
            failedLock.unlock()
            if succeeded && Defaults.shared.showItemsInSpotlight {
                saveState(IndexState(version: Self.indexVersion, lastIndexed: start, identifiers: result.identifiers))
            }
            finishUpdate()
        }
    }

    private func finishUpdate() {
        isUpdating = false
        if needsUpdate {
            needsUpdate = false
            update()
        }
    }

    private func loadState() -> IndexState? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONDecoder().decode(IndexState.self, from: data)
    }

    private func saveState(_ state: IndexState) {
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        } catch let error {
            DDLogError("SpotlightIndexer: can't save state - \(error)")
        }
    }
}

/// What Spotlight shows and searches for an item.
private struct SpotlightItem {
    let link: ItemLink
    let title: String
    let itemType: String
    let creators: [String]
    let creatorSummary: String?
    let year: Int?
    let publication: String?
    let libraryName: String
    let tags: [String]
    let abstract: String?
    let identifiers: [String]
    let dateAdded: Date
    let dateModified: Date

    func searchableItem(domainIdentifier: String) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: UTType.content)
        attributes.title = title
        attributes.displayName = title
        // "Hisakata et al. (2016) · Current Biology", as the items list shows an item.
        var description = ItemLink.creatorsAndYear(creatorSummary: creatorSummary, year: year)
        if let publication, !publication.isEmpty {
            description += description.isEmpty ? publication : " · " + publication
        }
        attributes.contentDescription = description.isEmpty ? itemType : description
        attributes.authorNames = creators
        attributes.keywords = tags + identifiers + [itemType]
        attributes.textContent = abstract
        attributes.containerDisplayName = libraryName
        attributes.addedDate = dateAdded
        attributes.contentModificationDate = dateModified
        let item = CSSearchableItem(uniqueIdentifier: link.selectURL.absoluteString, domainIdentifier: domainIdentifier, attributeSet: attributes)
        if #available(iOS 18.0, *) {
            item.associateAppEntity(ZoteroItemEntity(link: link, title: title, subtitle: attributes.contentDescription ?? ""), priority: 0)
        }
        return item
    }
}

private struct ReadSpotlightItemsDbRequest: DbResponseRequest {
    /// Identifiers of all items that should be in Spotlight, and the items to index now.
    typealias Response = (identifiers: Set<String>, changed: [SpotlightItem])

    /// Items modified since this date are indexed again. All items are indexed when it's nil.
    let changedSince: Date?
    /// Items indexed last time; others are indexed now whatever their date, e.g. ones restored from the trash.
    let indexedIdentifiers: Set<String>
    let schemaController: SchemaController
    let myLibraryName: String

    var needsWrite: Bool { return false }

    static let excludedTypes = [ItemTypes.note, ItemTypes.attachment, ItemTypes.annotation]

    func process(in database: Realm) throws -> Response {
        var groupNames: [Int: String] = [:]
        for group in database.objects(RGroup.self) {
            groupNames[group.identifier] = group.name
        }

        let items = database.objects(RItem.self)
            .filter("deleted = false AND trash = false AND parent = nil AND NOT rawType IN %@", Self.excludedTypes)
        var identifiers = Set<String>()
        var changed: [SpotlightItem] = []
        for item in items {
            guard let libraryId = item.libraryId else { continue }
            let link = ItemLink(libraryId: libraryId, key: item.key)
            let identifier = link.selectURL.absoluteString
            identifiers.insert(identifier)
            if let changedSince, item.dateModified < changedSince, indexedIdentifiers.contains(identifier) {
                continue
            }
            changed.append(spotlightItem(for: item, link: link, groupNames: groupNames))
        }
        return (identifiers, changed)
    }

    private func spotlightItem(for item: RItem, link: ItemLink, groupNames: [Int: String]) -> SpotlightItem {
        var abstract: String?
        var publication: String?
        var identifiers: [String] = []
        for field in item.fields {
            // RItem.publicationTitle is lowercased for sorting, so take the field as typed.
            if field.key == FieldKeys.Item.publicationTitle || field.baseKey == FieldKeys.Item.publicationTitle {
                publication = field.value
            }
            switch field.key {
            case FieldKeys.Item.abstract:
                abstract = field.value

            case FieldKeys.Item.doi, "ISBN", "ISSN", "citationKey":
                if !field.value.isEmpty {
                    identifiers.append(field.value)
                }

            default:
                break
            }
        }
        let libraryName: String
        switch link.libraryId {
        case .custom:
            libraryName = myLibraryName

        case .group(let groupId):
            libraryName = groupNames[groupId] ?? ""
        }
        let creators = item.creators.sorted(byKeyPath: "orderId").map { creator -> String in
            creator.name.isEmpty ? (creator.firstName + " " + creator.lastName).trimmingCharacters(in: .whitespaces) : creator.name
        }
        return SpotlightItem(
            link: link,
            title: item.displayTitle,
            itemType: schemaController.localized(itemType: item.rawType) ?? item.rawType,
            creators: Array(creators),
            creatorSummary: item.creatorSummary,
            year: item.hasParsedYear ? item.parsedYear : nil,
            publication: publication,
            libraryName: libraryName,
            tags: item.tags.compactMap({ $0.tag?.name }),
            abstract: abstract,
            identifiers: identifiers,
            dateAdded: item.dateAdded,
            dateModified: item.dateModified
        )
    }
}

extension NSUserActivity {
    /// The `zotero://select` link of the item, when the activity opens a Spotlight result of `SpotlightIndexer`.
    var spotlightItemURL: URL? {
        guard activityType == CSSearchableItemActionType,
              let identifier = userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let url = URL(string: identifier),
              ItemLink(selectURL: url) != nil
        else { return nil }
        return url
    }
}
