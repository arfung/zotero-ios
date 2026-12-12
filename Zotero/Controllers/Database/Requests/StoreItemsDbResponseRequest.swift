//
//  StoreItemsDbRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 08/02/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import RealmSwift

struct StoreItemsResponse {
    struct FilenameChange {
        let key: String
        let oldName: String
        let newName: String
        let contentType: String
    }

    enum Error: Swift.Error {
        case itemDeleted(ItemResponse)
        case itemChanged(ItemResponse)
        case noValidCreators(key: String, itemType: String)
        case invalidCreator(key: String, creatorType: String)
    }

    let changedFilenames: [FilenameChange]
    let conflicts: [Error]
}

struct StoreItemsDbResponseRequest: DbResponseRequest {
    typealias Response = StoreItemsResponse

    let responses: [ItemResponse]
    unowned let schemaController: SchemaController
    unowned let dateParser: DateParser
    let preferResponseData: Bool
    let denyIncorrectCreator: Bool
    /// When given with `preferResponseData`, local changes of an item which the remote didn't change since the last sync are kept, see `ItemMergeSources`.
    var mergeSources: ItemMergeSources?

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws -> StoreItemsResponse {
        var filenameChanges: [StoreItemsResponse.FilenameChange] = []
        var errors: [StoreItemsResponse.Error] = []

        for response in self.responses {
            do {
                let (_, change) = try StoreItemDbRequest(
                    response: response,
                    schemaController: self.schemaController,
                    dateParser: self.dateParser,
                    preferRemoteData: self.preferResponseData,
                    denyIncorrectCreator: self.denyIncorrectCreator,
                    mergeSources: self.mergeSources
                )
                .process(in: database)
                if let change = change {
                    filenameChanges.append(change)
                }
            } catch let error as StoreItemsResponse.Error {
                errors.append(error)
            } catch let error {
                throw error
            }
        }

        return StoreItemsResponse(changedFilenames: filenameChanges, conflicts: errors)
    }
}

struct StoreItemDbRequest: DbResponseRequest {
    typealias Response = (RItem, StoreItemsResponse.FilenameChange?)

    let response: ItemResponse
    unowned let schemaController: SchemaController
    unowned let dateParser: DateParser
    let preferRemoteData: Bool
    let denyIncorrectCreator: Bool
    var mergeSources: ItemMergeSources?

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws -> (RItem, StoreItemsResponse.FilenameChange?) {
        guard let libraryId = self.response.library.libraryId else { throw DbError.primaryKeyUnavailable }

        let item: RItem
        if let existing = database.objects(RItem.self).uniqueObject(key: response.key, libraryId: libraryId) {
            item = existing
        } else {
            item = RItem()
            database.add(item)
        }

        if !self.preferRemoteData {
            if item.deleted {
                throw StoreItemsResponse.Error.itemDeleted(self.response)
            }

            if item.isChanged {
                throw StoreItemsResponse.Error.itemChanged(self.response)
            }
        }

        // A local file which wasn't uploaded yet (e.g. a PDF with rotated or deleted pages) has its own `md5` and `mtime`. When newer remote changes of the item
        // still report the file which was last synced, the remote file didn't change, so the local values and the pending upload are kept until the upload finishes.
        let pendingFileFields = self.preferRemoteData ? self.pendingFileFields(of: item) : nil
        // Local changes which the remote didn't touch since the last sync are merged into the response, so that they aren't lost and are submitted again.
        let merge = self.preferRemoteData && !item.deleted && item.isChanged ? self.mergeSources.flatMap({ ItemMerge(item: item, response: self.response, sources: $0, schemaController: self.schemaController) }) : nil
        let localDateModified = item.dateModified

        if self.preferRemoteData {
            DDLogInfo("StoreItemDbRequest: reset item (\(response.key)) internal flags")
            item.deleted = false
            item.deleteAllChanges(database: database)
            if response.isFileAttachmentWithMissingRemoteFile {
                // `attachmentNeedsSync` both queues the file for upload and protects the local file from cleanup. The remote item reports no file, so the local file has not been uploaded yet
                // and the flag has to be kept, otherwise the upload would be cancelled permanently and the local file could be removed afterwards.
                if item.attachmentNeedsSync {
                    DDLogWarn("StoreItemDbRequest: keeping attachmentNeedsSync for \(response.key); remote item has no file")
                }
            } else {
                item.attachmentNeedsSync = false
            }
        }

        let result = try StoreItemDbRequest.update(
            item: item,
            libraryId: libraryId,
            with: merge?.response ?? self.response,
            denyIncorrectCreator: self.denyIncorrectCreator,
            schemaController: self.schemaController,
            dateParser: self.dateParser,
            database: database
        )

        if let merge, !merge.keptKeys.isEmpty {
            merge.markKeptChanges(of: item, localDateModified: localDateModified)
        }

        if let pendingFileFields {
            DDLogInfo("StoreItemDbRequest: keeping local file of \(response.key) which wasn't uploaded yet")
            for (key, value) in pendingFileFields {
                item.fields.filter(.key(key)).first?.value = value
            }
            item.attachmentNeedsSync = true
        }

        return result
    }

    /// Returns local `md5` and `mtime` of an attachment whose changed file waits for upload, if the response is a newer version of the item which reports the same
    /// remote file as the last sync.
    private func pendingFileFields(of item: RItem) -> [String: String]? {
        guard item.attachmentNeedsSync,
              self.response.version > item.version,
              !item.backendMd5.isEmpty,
              let remoteMd5 = self.response.fields[KeyBaseKeyPair(key: FieldKeys.Item.Attachment.md5, baseKey: nil)],
              remoteMd5 == item.backendMd5,
              let md5 = item.fields.filter(.key(FieldKeys.Item.Attachment.md5)).first?.value,
              let mtime = item.fields.filter(.key(FieldKeys.Item.Attachment.mtime)).first?.value,
              !md5.isEmpty,
              md5 != remoteMd5
        else { return nil }
        return [FieldKeys.Item.Attachment.md5: md5, FieldKeys.Item.Attachment.mtime: mtime]
    }

    static func update(
        item: RItem,
        libraryId: LibraryIdentifier,
        with response: ItemResponse,
        denyIncorrectCreator: Bool,
        schemaController: SchemaController,
        dateParser: DateParser,
        database: Realm
    ) throws -> (RItem, StoreItemsResponse.FilenameChange?) {
        item.key = response.key
        item.rawType = response.rawType
        item.localizedType = schemaController.localized(itemType: response.rawType) ?? ""
        item.inPublications = response.inPublications
        item.version = response.version
        if item.trash != response.isTrash {
            item.trash = response.isTrash
            item.trashDate = item.trash ? Date.now : nil
        }
        item.dateModified = response.dateModified
        item.dateAdded = response.dateAdded
        item.syncState = .synced
        item.syncRetries = 0
        item.lastSyncDate = Date(timeIntervalSince1970: 0)
        item.changeType = .sync
        item.libraryId = libraryId

        switch libraryId {
        case .custom(.myLibrary):
            item.lastRead = response.lastRead
            item.updateEffectiveLastRead()

        case .group:
            break
        }

        let filenameChange = self.syncFields(data: response, item: item, database: database, schemaController: schemaController, dateParser: dateParser)
        self.syncParent(key: response.parentKey, libraryId: libraryId, item: item, database: database)
        self.syncCollections(keys: response.collectionKeys, libraryId: libraryId, item: item, database: database)
        self.sync(tags: response.tags, libraryId: libraryId, item: item, database: database)
        try self.sync(creators: response.creators, item: item, denyIncorrectCreator: denyIncorrectCreator, schemaController: schemaController, database: database)
        self.sync(relations: response.relations, item: item, database: database)
        self.syncLinks(data: response, item: item, database: database)
        self.syncUsers(createdBy: response.createdBy, lastModifiedBy: response.lastModifiedBy, item: item, database: database)
        self.sync(rects: response.rects ?? [], in: item, database: database)
        self.sync(nextPageRects: response.nextPageRects ?? [], in: item, database: database)
        self.sync(paths: response.paths ?? [], in: item, database: database)

        // Item title depends on item type, creators and fields, so we update derived titles (displayTitle and sortTitle) after everything else synced
        item.updateDerivedTitles()

        return (item, filenameChange)
    }

    static func syncFields(data: ItemResponse, item: RItem, database: Realm, schemaController: SchemaController, dateParser: DateParser) -> StoreItemsResponse.FilenameChange? {
        var oldName: String?
        var newName: String?
        var contentType: String?
        let allFieldKeys = Array(data.fields.keys)

        let toRemove = item.fields.filter("NOT key IN %@", allFieldKeys.map({ $0.key }))
        database.delete(toRemove)

        var date: String?
        var publisher: String?
        var publicationTitle: String?
        var sortIndex: String?
        var md5: String?

        for keyPair in allFieldKeys {
            let value = data.fields[keyPair] ?? ""
            var field: RItemField

            // Backwards compatibility for fields that didn't store `annotationPosition` as `baseKey`. This is a precaution in case there is a field with the same key as a sub-field
            // of `annotationPosition`. If there is just one key with the same name, we can look up by just key and update the `baseKey` value appropriately. Otherwise we have to look up both `key`
            // and `baseKey`.
            let keyCount: Int
            let existingFieldFilter: NSPredicate
            if let baseKey = keyPair.baseKey {
                keyCount = allFieldKeys.filter({ $0.key == keyPair.key }).count
                existingFieldFilter = keyCount == 1 ? .key(keyPair.key) : .key(keyPair.key, andBaseKey: baseKey)
            } else {
                keyCount = 0
                existingFieldFilter = .key(keyPair.key)
            }

            if let existing = item.fields.filter(existingFieldFilter).first {
                if (existing.key == FieldKeys.Item.Attachment.filename || existing.baseKey == FieldKeys.Item.Attachment.filename) && existing.value != value {
                    oldName = existing.value
                    newName = value
                }
                if keyCount == 1 && existing.baseKey == nil {
                    existing.baseKey = keyPair.baseKey
                }
                // Backend returns "<null>" for md5 and mtime for item which was submitted, but attachment has not yet been uploaded. Just ignore these values, we have correct values stored locally
                // and they'll be submitted on upload of attachment.
                if value != "<null>" || existing.value.isEmpty {
                    existing.value = value
                }
                field = existing
            } else {
                field = RItemField()
                field.key = keyPair.key
                field.baseKey = keyPair.baseKey ?? schemaController.baseKey(for: data.rawType, field: keyPair.key)
                field.value = value
                item.fields.append(field)
            }

            switch (field.key, field.baseKey) {
            case (FieldKeys.Item.title, _), (_, FieldKeys.Item.title):
                item.baseTitle = value

            case (FieldKeys.Item.note, _) where item.rawType == ItemTypes.note:
                item.baseTitle = NotePreviewGenerator.preview(from: value) ?? ""
                item.htmlFreeContent = value.isEmpty ? nil : value

            case (FieldKeys.Item.Annotation.comment, _) where item.rawType == ItemTypes.annotation:
                item.htmlFreeContent = value.isEmpty ? nil : value.strippedRichTextTags

            case (FieldKeys.Item.Annotation.type, _) where item.rawType == ItemTypes.annotation:
                item.annotationType = value

            case (FieldKeys.Item.date, _):
                date = value

            case (FieldKeys.Item.publisher, _), (_, FieldKeys.Item.publisher):
                publisher = value

            case (FieldKeys.Item.publicationTitle, _), (_, FieldKeys.Item.publicationTitle):
                publicationTitle = value

            case (FieldKeys.Item.Annotation.sortIndex, _):
                sortIndex = value

            case (FieldKeys.Item.Attachment.md5, _):
                if value != "<null>" {
                    md5 = value
                }

            case (FieldKeys.Item.Attachment.contentType, _), (_, FieldKeys.Item.Attachment.contentType):
                contentType = value

            default: break
            }
        }

        if let date {
            item.setDateFieldMetadata(date, parser: dateParser)
        } else {
            item.clearDateFieldMedatada()
        }
        item.set(publisher: publisher)
        item.set(publicationTitle: publicationTitle)
        item.annotationSortIndex = sortIndex ?? ""
        item.backendMd5 = md5 ?? ""

        if let oldName = oldName, let newName = newName, let contentType = contentType {
            return StoreItemsResponse.FilenameChange(key: item.key, oldName: oldName, newName: newName, contentType: contentType)
        }
        return nil
    }

    static func sync(rects: [[Double]], in item: RItem, database: Realm) {
        sync(rects: rects, in: item.rects, database: database)
    }

    static func sync(nextPageRects: [[Double]], in item: RItem, database: Realm) {
        sync(rects: nextPageRects, in: item.nextPageRects, database: database)
    }

    private static func sync(rects: [[Double]], in itemRects: List<RRect>, database: Realm) {
        guard self.rects(rects, differFrom: itemRects) else { return }

        database.delete(itemRects)

        for rect in rects {
            let rRect = RRect()
            rRect.minX = rect[0]
            rRect.minY = rect[1]
            rRect.maxX = rect[2]
            rRect.maxY = rect[3]
            itemRects.append(rRect)
        }
    }

    private static func rects(_ rects: [[Double]], differFrom itemRects: List<RRect>) -> Bool {
        if rects.count != itemRects.count {
            return true
        }

        for rect in rects {
            // If rect can't be found in item, it must have changed
            if itemRects.filter("minX == %d and minY == %d and maxX == %d and maxY == %d", rect[0], rect[1], rect[2], rect[3]).first == nil {
                return true
            }
        }

        return false
    }

    static func sync(paths: [[Double]], in item: RItem, database: Realm) {
        guard self.paths(paths, differFrom: item.paths) else { return }

        database.delete(item.paths)

        for (idx, path) in paths.enumerated() {
            let rPath = RPath()
            rPath.sortIndex = idx

            for (idy, value) in path.enumerated() {
                let rCoordinate = RPathCoordinate()
                rCoordinate.value = value
                rCoordinate.sortIndex = idy
                rPath.coordinates.append(rCoordinate)
            }

            item.paths.append(rPath)
        }
    }

    private static func paths(_ paths: [[Double]], differFrom itemPaths: List<RPath>) -> Bool {
        if paths.count != itemPaths.count {
            return true
        }

        let sortedPaths = itemPaths.sorted(byKeyPath: "sortIndex")

        for idx in 0..<paths.count {
            let path = paths[idx]
            let itemPath = sortedPaths[idx]

            if path.count != itemPath.coordinates.count {
                return true
            }

            let sortedCoordinates = itemPath.coordinates.sorted(byKeyPath: "sortIndex")

            for idy in 0..<path.count {
                if path[idy] != sortedCoordinates[idy].value {
                    return true
                }
            }
        }

        return false
    }

    static func syncParent(key: String?, libraryId: LibraryIdentifier, item: RItem, database: Realm) {
        guard let key = key else {
            if item.parent != nil {
                item.parent = nil
            }
            return
        }

        let parent: RItem

        if let existing = database.objects(RItem.self).uniqueObject(key: key, libraryId: libraryId) {
            parent = existing
        } else {
            parent = RItem()
            parent.key = key
            parent.syncState = .dirty
            parent.lastSyncDate = Date(timeIntervalSince1970: 0)
            parent.libraryId = libraryId
            database.add(parent)
        }

        item.parent = parent
    }

    static func syncCollections(keys: Set<String>, libraryId: LibraryIdentifier, item: RItem, database: Realm) {
        // Remove item from collections, which are not in the `keys` array anymore
        for collection in item.collections.filter(.key(notIn: keys)) {
            guard let index = collection.items.index(of: item) else { continue }
            collection.items.remove(at: index)
        }

        guard !keys.isEmpty else { return }

        var toCreateKeys = keys
        let existingCollections = database.objects(RCollection.self).filter(.keys(keys, in: libraryId))

        // Add item to existing collections, which don't already contain the item
        for collection in existingCollections {
            if collection.items.filter(.key(item.key)).first == nil {
                collection.items.append(item)
            }
            toCreateKeys.remove(collection.key)
        }

        // Create remaining unknown collections
        for key in toCreateKeys {
            let collection = RCollection()
            collection.key = key
            collection.syncState = .dirty
            collection.lastSyncDate = Date(timeIntervalSince1970: 0)
            collection.libraryId = libraryId
            database.add(collection)

            collection.items.append(item)
        }
    }

    static func sync( tags: [TagResponse], libraryId: LibraryIdentifier, item: RItem, database: Realm) {
        // Remove item from tags, which are not in the `tags` array anymore
        let toRemove = item.tags.filter(.tagName(notIn: tags.map({ $0.tag })))
        let baseTagsToRemove = (try? ReadBaseTagsToDeleteDbRequest(fromTags: toRemove).process(in: database)) ?? []

        database.delete(toRemove)
        if !baseTagsToRemove.isEmpty {
            database.delete(database.objects(RTag.self).filter(.name(in: baseTagsToRemove)))
        }

        guard !tags.isEmpty else { return }

        let allTags = database.objects(RTag.self)

        for tag in tags {
            if let existing = item.tags.filter(.tagName(tag.tag)).first {
                if existing.type != tag.type {
                    existing.type = tag.type
                }
                continue
            }

            let rTag: RTag

            if let existing = allTags.filter(.name(tag.tag, in: libraryId)).first {
                rTag = existing
            } else {
                rTag = .create(name: tag.tag, color: nil, libraryId: libraryId)
                database.add(rTag)
            }

            let rTypedTag = RTypedTag()
            rTypedTag.type = tag.type
            database.add(rTypedTag)

            rTypedTag.item = item
            rTypedTag.tag = rTag
        }
    }

    static func sync(creators: [CreatorResponse], item: RItem, denyIncorrectCreator: Bool, schemaController: SchemaController, database: Realm) throws {
        switch item.rawType {
        case ItemTypes.annotation, ItemTypes.attachment, ItemTypes.note:
            // These item types don't support creators, so `validCreators` would always be empty.
            return

        default:
            break
        }

        database.delete(item.creators)

        guard let validCreators = schemaController.creators(for: item.rawType), !validCreators.isEmpty else {
            DDLogError("StoreItemsDbResponseRequest: can't find valid creators for item type \(item.rawType). Skipping creators.")
            throw StoreItemsResponse.Error.noValidCreators(key: item.key, itemType: item.rawType)
        }

        for (idx, object) in creators.enumerated() {
            let firstName = object.firstName ?? ""
            let lastName = object.lastName ?? ""
            let name = object.name ?? ""

            let creator = RCreator()
            creator.uuid = UUID().uuidString

            if validCreators.contains(where: { $0.creatorType == object.creatorType }) {
                creator.rawType = object.creatorType
            } else if denyIncorrectCreator {
                throw StoreItemsResponse.Error.invalidCreator(key: item.key, creatorType: object.creatorType)
            } else if let primaryCreator = validCreators.first(where: { $0.primary }) {
                DDLogError("StoreItemsDbResponseRquest: creator type '\(object.creatorType)' isn't valid for \(item.rawType) - changing to primary creator")
                creator.rawType = primaryCreator.creatorType
            } else {
                DDLogError("StoreItemsDbResponseRquest: creator type '\(object.creatorType)' isn't valid for \(item.rawType) and primary creator doesn't exist - changing to first valid creator")
                creator.rawType = validCreators[0].creatorType
            }

            creator.firstName = firstName
            creator.lastName = lastName
            creator.name = name
            creator.orderId = idx
            creator.primary = schemaController.creatorIsPrimary(creator.rawType, itemType: item.rawType)
            item.creators.append(creator)
        }

        item.updateCreatorSummary()
    }

    static func sync(relations: [String: Any], item: RItem, database: Realm) {
        let allKeys = Array(relations.keys)
        let toRemove = item.relations.filter("NOT type IN %@", allKeys)
        database.delete(toRemove)

        for key in allKeys {
            guard let anyValue = relations[key] else { continue }

            let value: String
            if let _value = anyValue as? String {
                value = _value
            } else if let _value = anyValue as? [String] {
                value = _value.joined(separator: ";")
            } else {
                value = ""
            }

            let relation: RRelation
            if let existing = item.relations.filter("type = %@", key).first {
                relation = existing
            } else {
                relation = RRelation()
                relation.type = key
                item.relations.append(relation)
            }

            relation.urlString = value
        }
    }

    static func syncLinks(data: ItemResponse, item: RItem, database: Realm) {
        database.delete(item.links)

        guard let links = data.links else { return }

        if let link = links.`self` {
            self.syncLink(data: link, type: LinkType.me.rawValue, item: item, database: database)
        }
        if let link = links.up {
            self.syncLink(data: link, type: LinkType.up.rawValue, item: item, database: database)
        }
        if let link = links.alternate {
            self.syncLink(data: link, type: LinkType.alternate.rawValue, item: item, database: database)
        }
        if let link = links.enclosure {
            self.syncLink(data: link, type: LinkType.enclosure.rawValue, item: item, database: database)
        }
    }

    private static func syncLink(data: LinkResponse, type: String, item: RItem, database: Realm) {
        let link = RLink()
        link.type = type
        link.contentType = data.type ?? ""
        link.href = data.href
        link.title = data.title ?? ""
        link.length = data.length ?? 0
        item.links.append(link)
    }

    static func syncUsers(createdBy: UserResponse?, lastModifiedBy: UserResponse?, item: RItem, database: Realm) {
        if item.createdBy?.isInvalidated == true || item.createdBy?.identifier != createdBy?.id {
            let user = item.createdBy?.isInvalidated == true ? nil : item.createdBy

            item.createdBy = createdBy.flatMap({ self.createUser(from: $0, in: database) })

            if let user = user, user.createdBy.isEmpty && user.modifiedBy.isEmpty {
                database.delete(user)
            }
        }

        if item.lastModifiedBy?.isInvalidated == true || item.lastModifiedBy?.identifier != lastModifiedBy?.id {
            let user = item.lastModifiedBy?.isInvalidated == true ? nil : item.lastModifiedBy

            item.lastModifiedBy = lastModifiedBy.flatMap({ self.createUser(from: $0, in: database) })

            if let user = user, user.createdBy.isEmpty && user.modifiedBy.isEmpty {
                database.delete(user)
            }
        }
    }

    private static func createUser(from response: UserResponse, in database: Realm) -> RUser {
        if let user = database.object(ofType: RUser.self, forPrimaryKey: response.id) {
            if user.name != response.name {
                user.name = response.name
            }
            if user.username != response.username {
                user.username = response.username
            }
            return user
        }

        let user = RUser()
        user.identifier = response.id
        user.name = response.name
        user.username = response.username
        database.add(user)
        return user
    }
}

/// Sources for a three-way merge of downloaded items with their local changes.
struct ItemMergeSources {
    /// Remote JSON objects of the downloaded items, by key.
    let remoteJsons: [String: [String: Any]]
    /// Returns the JSON object of an item as it was last synced, which is the common base of its local and remote version, if it's cached.
    let lastSyncedJson: (String) -> [String: Any]?
}

/// Three-way merge of an item's local changes with a newer remote version, with the last synced version as base. Local changes to parts which the remote didn't
/// change are kept, tags and collections which were added or removed locally are added to or removed from the remote ones. When both sides changed the same part
/// differently, the later edit (by `dateModified`) wins.
struct ItemMerge {
    private static let ignoredKeys: Set<String> = ["key", "version", "dateModified", "dateAdded", FieldKeys.Item.Attachment.md5, FieldKeys.Item.Attachment.mtime]
    private static let nonFieldKeys: Set<String> = ["itemType", "deleted", "tags", "collections", "relations", "parentItem", "creators", "lastRead", FieldKeys.Item.Annotation.position]

    /// Remote version with the kept local changes applied.
    let response: ItemResponse
    /// Keys (as in `RItem.updateParameters`) of local changes which differ from the remote version and still have to be submitted.
    let keptKeys: Set<String>

    init?(item: RItem, response: ItemResponse, sources: ItemMergeSources, schemaController: SchemaController) {
        guard var json = sources.remoteJsons[response.key],
              let remoteData = json["data"] as? [String: Any],
              let baseData = sources.lastSyncedJson(response.key)?["data"] as? [String: Any],
              let localData = item.updateParameters
        else { return nil }

        let localIsNewer = item.dateModified > response.dateModified
        var data = remoteData
        var kept: Set<String> = []

        for (key, localValue) in localData where !Self.ignoredKeys.contains(key) {
            // A field which the remote version doesn't have isn't valid for its item type.
            guard Self.nonFieldKeys.contains(key) || remoteData[key] != nil else { continue }
            let baseValue = baseData[key]
            let remoteValue = remoteData[key]

            switch key {
            case "tags":
                let id: ([String: Any]) -> String? = { $0["tag"] as? String }
                if let merged = Self.mergeSets(base: Self.array(baseValue), local: Self.array(localValue), remote: Self.array(remoteValue), id: id) {
                    data[key] = merged
                    kept.insert(key)
                }

            case "collections":
                let id: (String) -> String? = { $0 }
                if let merged = Self.mergeSets(base: Self.array(baseValue), local: Self.array(localValue), remote: Self.array(remoteValue), id: id) {
                    data[key] = merged
                    kept.insert(key)
                }

            default:
                guard !Self.equal(localValue, remoteValue) else { continue }
                if Self.equal(remoteValue, baseValue) || localIsNewer {
                    data[key] = localValue
                    kept.insert(key)
                } else {
                    DDLogWarn("ItemMerge: newer remote change of \(response.key) replaced local change of \(key)")
                }
            }
        }

        json["data"] = data
        guard let merged = try? ItemResponse(response: json, schemaController: schemaController) else {
            DDLogError("ItemMerge: can't parse merged item \(response.key)")
            return nil
        }
        if !kept.isEmpty {
            DDLogInfo("ItemMerge: keeping local changes of \(response.key): \(kept.sorted())")
        }
        self.response = merged
        self.keptKeys = kept
    }

    /// Records the kept local changes of an item which was updated with `response`, so that they are submitted.
    func markKeptChanges(of item: RItem, localDateModified: Date) {
        var changes: RItemChanges = []
        for key in self.keptKeys {
            switch key {
            case "itemType": changes.insert(.type)
            case "deleted": changes.insert(.trash)
            case "tags": changes.insert(.tags)
            case "collections": changes.insert(.collections)
            case "relations": changes.insert(.relations)
            case "parentItem": changes.insert(.parent)
            case "creators": changes.insert(.creators)
            case "lastRead": changes.insert(.lastRead)
            case FieldKeys.Item.Annotation.position: changes.insert(.rects)

            default:
                changes.insert(.fields)
                item.fields.filter("key = %@ AND (baseKey = nil OR baseKey != %@)", key, FieldKeys.Item.Annotation.position).first?.changed = true
            }
        }
        item.changes.append(RObjectChange.create(changes: changes))
        if localDateModified > item.dateModified {
            item.dateModified = localDateModified
        }
    }

    /// Applies entries added and removed locally since `base` to `remote`. Returns `nil` when the result has the same entries as `remote`.
    private static func mergeSets<T>(base: [T], local: [T], remote: [T], id: (T) -> String?) -> [T]? {
        let baseIds = Set(base.compactMap(id))
        let localIds = Set(local.compactMap(id))
        let remoteIds = Set(remote.compactMap(id))
        let removed = baseIds.subtracting(localIds)
        let added = localIds.subtracting(baseIds)
        guard !removed.isDisjoint(with: remoteIds) || !added.isSubset(of: remoteIds) else { return nil }

        var result = remote.filter({ id($0).flatMap({ !removed.contains($0) }) ?? true })
        var resultIds = Set(result.compactMap(id))
        for entry in local {
            guard let entryId = id(entry), added.contains(entryId), !resultIds.contains(entryId) else { continue }
            result.append(entry)
            resultIds.insert(entryId)
        }
        return result
    }

    private static func array<T>(_ value: Any?) -> [T] {
        return (value as? [T]) ?? []
    }

    /// Compares JSON values, treating missing, empty and `false` values as equal.
    static func equal(_ lValue: Any?, _ rValue: Any?) -> Bool {
        switch (self.normalized(lValue), self.normalized(rValue)) {
        case (.none, .none):
            return true

        case (.some(let lValue), .some(let rValue)):
            return lValue.isEqual(rValue)

        default:
            return false
        }
    }

    private static func normalized(_ value: Any?) -> NSObject? {
        guard let value, !(value is NSNull) else { return nil }
        switch value {
        case let string as String:
            return string.isEmpty ? nil : string as NSString

        case let number as NSNumber:
            return number.doubleValue == 0 ? nil : number

        case let array as [Any]:
            return array.isEmpty ? nil : array as NSArray

        case let dictionary as [String: Any]:
            return dictionary.isEmpty ? nil : dictionary as NSDictionary

        default:
            return value as AnyObject as? NSObject
        }
    }
}
