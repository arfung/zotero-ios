//
//  AdvancedSearchDbRequests.swift
//  Zotero
//
//  Values the advanced search offers for its conditions, and saving a search.
//

import Foundation

import RealmSwift

struct ReadAdvancedSearchOptionsDbRequest: DbResponseRequest {
    struct Response {
        /// Collections in tree order, the names indented by depth.
        let collections: [AdvancedSearchModel.Option]
        let savedSearches: [AdvancedSearchModel.Option]
        /// People who made annotations in a group.
        let users: [AdvancedSearchModel.Option]
        let savedSearchNames: [String]
    }

    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Response {
        let rCollections = database.objects(RCollection.self).filter(.library(with: libraryId)).filter(.deleted(false)).filter(.isTrash(false))
        var children: [String?: [RCollection]] = [:]
        for collection in rCollections {
            children[collection.parentKey, default: []].append(collection)
        }
        var collections: [AdvancedSearchModel.Option] = []
        func append(parentKey: String?, depth: Int) {
            let sorted = (children[parentKey] ?? []).sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
            for collection in sorted {
                collections.append(AdvancedSearchModel.Option(value: collection.key, label: String(repeating: "    ", count: depth) + collection.name))
                append(parentKey: collection.key, depth: depth + 1)
            }
        }
        append(parentKey: nil, depth: 0)

        let searches = database.objects(RSearch.self).filter(.library(with: libraryId)).filter("deleted = false AND trash = false").sorted(byKeyPath: "name")
        let savedSearches = searches.map({ AdvancedSearchModel.Option(value: $0.key, label: $0.name) })

        var users: [AdvancedSearchModel.Option] = []
        if case .group = libraryId {
            var seen: Set<Int> = []
            let annotations = database.objects(RItem.self).filter(.library(with: libraryId)).filter("rawType = %@ AND createdBy != nil", ItemTypes.annotation)
            for annotation in annotations {
                guard let user = annotation.createdBy, !seen.contains(user.identifier) else { continue }
                seen.insert(user.identifier)
                users.append(AdvancedSearchModel.Option(value: "\(user.identifier)", label: user.name.isEmpty ? user.username : user.name))
            }
            users.sort(by: { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending })
        }

        return Response(collections: collections, savedSearches: Array(savedSearches), users: users, savedSearchNames: searches.map({ $0.name }))
    }
}

struct CreateSearchDbRequest: DbRequest {
    let key: String
    let name: String
    let conditions: [SearchCondition]
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        let search = RSearch()
        search.key = key
        search.name = name
        search.dateModified = Date()
        search.syncState = .synced
        search.libraryId = libraryId
        for (index, condition) in conditions.enumerated() {
            let rCondition = RCondition()
            rCondition.condition = condition.condition
            rCondition.operator = condition.operator
            rCondition.value = condition.value
            rCondition.sortId = index
            search.conditions.append(rCondition)
        }
        search.changes.append(RObjectChange.create(changes: RSearchChanges.all))
        search.changeType = .user
        database.add(search)
    }
}

extension AdvancedSearch {
    /// The search limited to the given collection or saved search, as desktop saves a search made in one.
    func scoped(to collectionId: CollectionIdentifier, includeSubcollections: Bool) -> AdvancedSearch {
        let scope: SearchCondition
        switch collectionId {
        case .collection(let key):
            scope = SearchCondition(condition: "collection", operator: SearchOperator.is.rawValue, value: key)

        case .search(let key):
            scope = SearchCondition(condition: "savedSearch", operator: SearchOperator.is.rawValue, value: key)

        case .custom:
            return self
        }

        var search = self
        if search.root.joinMode == .any {
            // The scope applies to every result, so the conditions which any may match go in a group of their own
            let group = SearchGroup(joinMode: .any, resultLevel: .any, children: search.root.children)
            search.root.joinMode = .all
            search.root.children = [.group(group)]
        }
        search.root.children.append(.condition(scope))
        if case .collection = collectionId, includeSubcollections {
            search.recursive = true
        }
        return search
    }
}
