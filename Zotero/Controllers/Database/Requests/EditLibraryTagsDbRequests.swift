//
//  EditLibraryTagsDbRequests.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

// Edits of tags across a library, as desktop's tag selector makes them (`Zotero.Tags.rename`, `removeFromLibrary`, `setColor` and
// `toggleItemsListTags`). Items whose tags change are uploaded with their new tags, which is how the server learns of them.

extension RItem {
    /// Marks the tags of the item as changed by the user, so that they are uploaded.
    fileprivate func markTagsChanged(updateDateModified: Bool) {
        // TMP: Temporary fix for Realm issue (https://github.com/realm/realm-core/issues/4994). Deletion of tag is not reported, so let's assign a value so that changes are visible in items list.
        rawType = rawType
        changeType = .user
        changes.append(RObjectChange.create(changes: RItemChanges.tags))
        if updateDateModified {
            dateModified = Date()
        }
    }

    fileprivate func hasTag(named name: String) -> Bool {
        return tags.filter(.tagName(name)).first != nil
    }
}

extension Realm {
    /// The tag of the given name in a library, created if there is none.
    fileprivate func tag(named name: String, in libraryId: LibraryIdentifier) -> RTag {
        if let existing = objects(RTag.self).filter(.name(name, in: libraryId)).first {
            return existing
        }
        let tag = RTag.create(name: name, libraryId: libraryId)
        add(tag)
        return tag
    }

    fileprivate func addTypedTag(_ tag: RTag, type: RTypedTag.Kind, to item: RItem) {
        let typedTag = RTypedTag()
        typedTag.type = type
        add(typedTag)
        typedTag.item = item
        typedTag.tag = tag
    }
}

/// Renames a tag in all items of a library. When a tag of the new name exists, the two are merged. A color moves to the new name, at the old
/// name's position.
struct RenameTagDbRequest: DbRequest {
    let libraryId: LibraryIdentifier
    let oldName: String
    let newName: String

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        let oldName = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, oldName != newName else { return }

        var colors = LibraryTagColors.entries(in: libraryId, database: database)
        let oldTag = database.objects(RTag.self).filter(.name(oldName, in: libraryId)).first

        if let oldTag, !oldTag.tags.isEmpty {
            let newTag = database.tag(named: newName, in: libraryId)
            for typedTag in Array(oldTag.tags) {
                guard let item = typedTag.item else {
                    database.delete(typedTag)
                    continue
                }
                if item.hasTag(named: newName) {
                    database.delete(typedTag)
                } else {
                    // Desktop makes renamed tags manual
                    typedTag.tag = newTag
                    typedTag.type = .manual
                }
                // Desktop doesn't change the date modified of items when renaming a tag
                item.markTagsChanged(updateDateModified: false)
            }
        }

        if let index = colors.firstIndex(where: { $0.name == oldName }) {
            let color = colors.remove(at: index).color
            colors.removeAll(where: { $0.name == newName })
            colors.insert(TagColorEntry(name: newName, color: color), at: min(index, colors.count))
            LibraryTagColors.store(colors, in: libraryId, database: database)
        }

        if let oldTag, !oldTag.isInvalidated {
            database.delete(oldTag)
        }
    }
}

/// Removes tags from all items of a library and deletes them with their colors.
struct DeleteTagsFromLibraryDbRequest: DbRequest {
    let libraryId: LibraryIdentifier
    let names: Set<String>

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        let colors = LibraryTagColors.entries(in: libraryId, database: database)

        for tag in database.objects(RTag.self).filter(.names(Array(names), in: libraryId)) {
            for typedTag in Array(tag.tags) {
                typedTag.item?.markTagsChanged(updateDateModified: false)
                database.delete(typedTag)
            }
        }

        let remainingColors = colors.filter({ !names.contains($0.name) })
        if remainingColors.count != colors.count {
            LibraryTagColors.store(remainingColors, in: libraryId, database: database)
        }

        let remaining = database.objects(RTag.self).filter(.names(Array(names), in: libraryId))
        database.delete(remaining)
    }
}

/// Replaces a tag with several tags in all items of a library, keeping the type of the tag (desktop's "Split…").
struct SplitTagDbRequest: DbRequest {
    let libraryId: LibraryIdentifier
    let name: String
    let newNames: [String]

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        guard let tag = database.objects(RTag.self).filter(.name(name, in: libraryId)).first else { return }
        let newNames = newNames.filter({ $0 != name })
        guard !newNames.isEmpty else { return }
        let newTags = newNames.map({ database.tag(named: $0, in: libraryId) })

        for typedTag in Array(tag.tags) {
            guard let item = typedTag.item else {
                database.delete(typedTag)
                continue
            }
            for newTag in newTags where !item.hasTag(named: newTag.name) {
                database.addTypedTag(newTag, type: typedTag.type, to: item)
            }
            database.delete(typedTag)
            item.markTagsChanged(updateDateModified: true)
        }

        // As on desktop, a color stays with the old name.
        if tag.color.isEmpty {
            database.delete(tag)
        }
    }
}

/// Assigns, moves or removes the color of a tag, as desktop's `Zotero.Tags.setColor`.
struct SetTagColorDbRequest: DbRequest {
    let libraryId: LibraryIdentifier
    let name: String
    /// Hex color, `nil` removes the color.
    let color: String?
    /// Position among the colored tags, `nil` keeps the current one, or adds a newly colored tag at the end.
    let position: Int?

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var colors = LibraryTagColors.entries(in: libraryId, database: database)
        let currentIndex = colors.firstIndex(where: { $0.name == name })

        if let color {
            var position = position
            if let currentIndex {
                position = position ?? currentIndex
                colors.remove(at: currentIndex)
            }
            let entry = TagColorEntry(name: name, color: color)
            if let position, position < colors.count {
                colors.insert(entry, at: max(0, position))
            } else {
                colors.append(entry)
            }
        } else {
            guard let currentIndex else { return }
            colors.remove(at: currentIndex)
        }

        LibraryTagColors.store(colors, in: libraryId, database: database)
    }
}

/// Adds a tag to the given items, or removes it from all of them when all of them have it (the number keys of desktop's items list).
struct ToggleTagOnItemsDbRequest: DbRequest {
    let keys: Set<String>
    let libraryId: LibraryIdentifier
    let tagName: String

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        let items = Array(database.objects(RItem.self).filter(.keys(keys, in: libraryId)))
        guard !items.isEmpty else { return }

        if items.allSatisfy({ $0.hasTag(named: tagName) }) {
            for item in items {
                database.delete(item.tags.filter(.tagName(tagName)))
                item.markTagsChanged(updateDateModified: true)
            }
            return
        }

        // A colored tag may have no items, and then no object either
        let tag = database.tag(named: tagName, in: libraryId)
        for item in items where !item.hasTag(named: tagName) {
            database.addTypedTag(tag, type: .manual, to: item)
            item.markTagsChanged(updateDateModified: true)
        }
    }
}

/// Removes all colored tags from the given items (the 0 key of desktop's items list).
struct RemoveColoredTagsFromItemsDbRequest: DbRequest {
    let keys: Set<String>
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        for item in Array(database.objects(RItem.self).filter(.keys(keys, in: libraryId))) {
            let colored = item.tags.filter("tag.color != \"\"")
            guard !colored.isEmpty else { continue }
            database.delete(colored)
            // Desktop doesn't change the date modified here
            item.markTagsChanged(updateDateModified: false)
        }
    }
}
