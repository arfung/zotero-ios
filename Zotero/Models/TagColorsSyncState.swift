//
//  TagColorsSyncState.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

/// Local changes of a library's `tagColors` setting which wait to be uploaded.
///
/// Tag colors and positions are stored on `RTag` (`color` and `order`), which has no change tracking, so libraries whose colors changed are
/// kept here, each with a token of its latest change. An upload clears the change only if no newer one came in the meantime.
enum TagColorsSyncState {
    /// Key of the synced setting, as desktop writes it.
    static let settingKey = "tagColors"
    /// Desktop allows this many colored tags in a library (`Zotero.Tags.MAX_COLORED_TAGS`).
    static let maxColoredTags = 9

    private static let defaultsKey = "PendingTagColorsChanges"
    private static let lock = NSLock()

    /// Marks the colors of a library as changed and returns the token of this change.
    @discardableResult
    static func markChanged(libraryId: LibraryIdentifier) -> String {
        let token = UUID().uuidString
        update { $0[key(for: libraryId)] = token }
        return token
    }

    /// Token of the latest change of the colors of a library that wasn't uploaded yet, if there is one.
    static func pendingToken(for libraryId: LibraryIdentifier) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return stored[key(for: libraryId)]
    }

    /// Forgets the change of a library once it was uploaded. With a token, only if no other change came after it.
    static func clear(libraryId: LibraryIdentifier, token: String?) {
        update { changes in
            let key = key(for: libraryId)
            guard token == nil || changes[key] == token else { return }
            changes[key] = nil
        }
    }

    static func clearAll() {
        update { $0 = [:] }
    }

    private static var stored: [String: String] {
        return UserDefaults.zotero.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }

    private static func update(_ change: (inout [String: String]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var changes = stored
        change(&changes)
        if changes.isEmpty {
            UserDefaults.zotero.removeObject(forKey: defaultsKey)
        } else {
            UserDefaults.zotero.set(changes, forKey: defaultsKey)
        }
    }

    private static func key(for libraryId: LibraryIdentifier) -> String {
        switch libraryId {
        case .custom:
            return "u"

        case .group(let id):
            return "g\(id)"
        }
    }
}

/// A colored tag of a library: an entry of the `tagColors` setting.
struct TagColorEntry: Equatable {
    let name: String
    let color: String
}

enum LibraryTagColors {
    /// Colored tags of a library in the order of the `tagColors` setting.
    static func entries(in libraryId: LibraryIdentifier, database: Realm) -> [TagColorEntry] {
        return database.objects(RTag.self)
            .filter(.library(with: libraryId))
            .filter("color != \"\"")
            .sorted(byKeyPath: "order")
            .map({ TagColorEntry(name: $0.name, color: $0.color) })
    }

    /// Stores the colored tags of a library and marks the setting for upload. Tags which lose their color and no longer have items are deleted,
    /// tags which get a color without having items are created, as desktop keeps colors of tags no item has.
    static func store(_ entries: [TagColorEntry], in libraryId: LibraryIdentifier, database: Realm) {
        let names = Set(entries.map({ $0.name }))
        let tags = database.objects(RTag.self).filter(.library(with: libraryId))

        for tag in Array(tags.filter("color != \"\"").filter(.name(notIn: names))) {
            tag.color = ""
            redraw(itemsOf: tag)
            if tag.tags.isEmpty {
                database.delete(tag)
            }
        }

        for (index, entry) in entries.enumerated() {
            if let tag = tags.filter(.name(entry.name)).first {
                guard tag.color != entry.color || tag.order != index else { continue }
                tag.color = entry.color
                tag.order = index
                redraw(itemsOf: tag)
            } else {
                database.add(RTag.create(name: entry.name, color: entry.color, libraryId: libraryId, order: index))
            }
        }

        TagColorsSyncState.markChanged(libraryId: libraryId)

        func redraw(itemsOf tag: RTag) {
            for typedTag in tag.tags {
                guard let item = typedTag.item else { continue }
                // Assigning a value reports the item as modified, so that lists redraw its tag colors.
                item.rawType = item.rawType
            }
        }
    }
}

struct ReadTagColorEntriesDbRequest: DbResponseRequest {
    typealias Response = [TagColorEntry]

    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> [TagColorEntry] {
        return LibraryTagColors.entries(in: libraryId, database: database)
    }
}
