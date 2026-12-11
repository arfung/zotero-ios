//
//  LibraryTagEditsSpec.swift
//  ZoteroTests
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import Nimble
import Quick
import RealmSwift

final class LibraryTagEditsSpec: QuickSpec {
    override class func spec() {
        describe("editing tags of a library") {
            let libraryId: LibraryIdentifier = .custom(.myLibrary)
            let groupId: LibraryIdentifier = .group(42)
            var realm: Realm!

            beforeEach {
                TagColorsSyncState.clearAll()
                realm = try! Realm(configuration: Realm.Configuration(inMemoryIdentifier: UUID().uuidString))
                try! realm.write {
                    let library = RCustomLibrary()
                    library.type = .myLibrary
                    realm.add(library)
                }
            }

            afterEach {
                TagColorsSyncState.clearAll()
            }

            @discardableResult
            func createItem(_ key: String, tags: [(String, RTypedTag.Kind)] = [], in library: LibraryIdentifier = libraryId) -> RItem {
                let item = RItem()
                item.key = key
                item.rawType = "journalArticle"
                item.libraryId = library
                realm.add(item)
                for (name, type) in tags {
                    let tag = realm.objects(RTag.self).filter(.name(name, in: library)).first ?? {
                        let tag = RTag.create(name: name, libraryId: library)
                        realm.add(tag)
                        return tag
                    }()
                    let typedTag = RTypedTag()
                    typedTag.type = type
                    realm.add(typedTag)
                    typedTag.item = item
                    typedTag.tag = tag
                }
                return item
            }

            func setColors(_ colors: [(String, String)], in library: LibraryIdentifier = libraryId) {
                for (index, (name, color)) in colors.enumerated() {
                    if let tag = realm.objects(RTag.self).filter(.name(name, in: library)).first {
                        tag.color = color
                        tag.order = index
                    } else {
                        realm.add(RTag.create(name: name, color: color, libraryId: library, order: index))
                    }
                }
            }

            func tagNames(of key: String, in library: LibraryIdentifier = libraryId) -> [String] {
                let item = realm.objects(RItem.self).uniqueObject(key: key, libraryId: library)!
                return item.tags.compactMap({ $0.tag?.name }).sorted()
            }

            func colors(in library: LibraryIdentifier = libraryId) -> [TagColorEntry] {
                return LibraryTagColors.entries(in: library, database: realm)
            }

            func perform(_ request: DbRequest) {
                try! realm.write {
                    try! request.process(in: realm)
                }
            }

            func hasTagChanges(_ key: String, in library: LibraryIdentifier = libraryId) -> Bool {
                let item = realm.objects(RItem.self).uniqueObject(key: key, libraryId: library)!
                return item.changedFields.contains(.tags) && item.changeType == .user
            }

            it("renames a tag in all items and merges it into an existing tag") {
                try! realm.write {
                    createItem("AAAAAAAA", tags: [("old", .automatic)])
                    createItem("BBBBBBBB", tags: [("old", .manual), ("new", .manual)])
                    createItem("CCCCCCCC", tags: [("other", .manual)])
                }

                perform(RenameTagDbRequest(libraryId: libraryId, oldName: "old", newName: " new "))

                expect(tagNames(of: "AAAAAAAA")).to(equal(["new"]))
                expect(tagNames(of: "BBBBBBBB")).to(equal(["new"]))
                expect(tagNames(of: "CCCCCCCC")).to(equal(["other"]))
                // Renamed tags become manual, as on desktop
                expect(realm.objects(RItem.self).uniqueObject(key: "AAAAAAAA", libraryId: libraryId)!.tags.first?.type).to(equal(.manual))
                expect(realm.objects(RTag.self).filter(.name("old", in: libraryId)).count).to(equal(0))
                expect(realm.objects(RTag.self).filter(.name("new", in: libraryId)).count).to(equal(1))
                expect(hasTagChanges("AAAAAAAA")).to(beTrue())
                expect(hasTagChanges("BBBBBBBB")).to(beTrue())
                expect(hasTagChanges("CCCCCCCC")).to(beFalse())
                // No color was involved
                expect(TagColorsSyncState.pendingToken(for: libraryId)).to(beNil())
            }

            it("moves the color of a renamed tag to the new name at the old position") {
                try! realm.write {
                    createItem("AAAAAAAA", tags: [("first", .manual), ("second", .manual)])
                    setColors([("first", "#FF6666"), ("second", "#2EA8E5"), ("third", "#5FB236")])
                }

                perform(RenameTagDbRequest(libraryId: libraryId, oldName: "second", newName: "renamed"))

                expect(colors()).to(equal([
                    TagColorEntry(name: "first", color: "#FF6666"),
                    TagColorEntry(name: "renamed", color: "#2EA8E5"),
                    TagColorEntry(name: "third", color: "#5FB236")
                ]))
                expect(tagNames(of: "AAAAAAAA")).to(equal(["first", "renamed"]))
                expect(TagColorsSyncState.pendingToken(for: libraryId)).toNot(beNil())
            }

            it("renames a colored tag which no item has") {
                try! realm.write {
                    setColors([("lonely", "#FF6666")])
                }

                perform(RenameTagDbRequest(libraryId: libraryId, oldName: "lonely", newName: "still lonely"))

                expect(colors()).to(equal([TagColorEntry(name: "still lonely", color: "#FF6666")]))
                expect(realm.objects(RTag.self).filter(.name("lonely", in: libraryId)).count).to(equal(0))
            }

            it("deletes a tag from all items with its color") {
                try! realm.write {
                    createItem("AAAAAAAA", tags: [("gone", .manual), ("kept", .manual)])
                    createItem("BBBBBBBB", tags: [("gone", .automatic)])
                    setColors([("kept", "#FF6666"), ("gone", "#2EA8E5")])
                }

                perform(DeleteTagsFromLibraryDbRequest(libraryId: libraryId, names: ["gone"]))

                expect(tagNames(of: "AAAAAAAA")).to(equal(["kept"]))
                expect(tagNames(of: "BBBBBBBB")).to(beEmpty())
                expect(hasTagChanges("AAAAAAAA")).to(beTrue())
                expect(hasTagChanges("BBBBBBBB")).to(beTrue())
                expect(realm.objects(RTag.self).filter(.name("gone", in: libraryId)).count).to(equal(0))
                expect(realm.objects(RTypedTag.self).filter("item == nil").count).to(equal(0))
                expect(colors()).to(equal([TagColorEntry(name: "kept", color: "#FF6666")]))
                expect(TagColorsSyncState.pendingToken(for: libraryId)).toNot(beNil())
            }

            it("splits a tag keeping its type") {
                try! realm.write {
                    createItem("AAAAAAAA", tags: [("a; b", .automatic)])
                    createItem("BBBBBBBB", tags: [("a; b", .manual), ("b", .manual)])
                }

                perform(SplitTagDbRequest(libraryId: libraryId, name: "a; b", newNames: ["a", "b"]))

                expect(tagNames(of: "AAAAAAAA")).to(equal(["a", "b"]))
                expect(tagNames(of: "BBBBBBBB")).to(equal(["a", "b"]))
                let item = realm.objects(RItem.self).uniqueObject(key: "AAAAAAAA", libraryId: libraryId)!
                expect(item.tags.map({ $0.type })).to(allPass(equal(.automatic)))
                expect(realm.objects(RTag.self).filter(.name("a; b", in: libraryId)).count).to(equal(0))
            }

            it("assigns, moves and removes colors as desktop's setColor") {
                try! realm.write {
                    createItem("AAAAAAAA", tags: [("x", .manual)])
                    setColors([("one", "#FF6666"), ("two", "#2EA8E5")])
                }

                // A new colored tag goes to the end, and a tag of no item is created
                perform(SetTagColorDbRequest(libraryId: libraryId, name: "x", color: "#5FB236", position: nil))
                expect(colors().map({ $0.name })).to(equal(["one", "two", "x"]))

                // Moving keeps the color
                perform(SetTagColorDbRequest(libraryId: libraryId, name: "x", color: "#5FB236", position: 0))
                expect(colors().map({ $0.name })).to(equal(["x", "one", "two"]))

                // A color without a position stays in place
                perform(SetTagColorDbRequest(libraryId: libraryId, name: "one", color: "#A28AE5", position: nil))
                expect(colors()).to(equal([
                    TagColorEntry(name: "x", color: "#5FB236"),
                    TagColorEntry(name: "one", color: "#A28AE5"),
                    TagColorEntry(name: "two", color: "#2EA8E5")
                ]))

                // Removing the color of a tag which no item has deletes the tag
                perform(SetTagColorDbRequest(libraryId: libraryId, name: "two", color: nil, position: nil))
                expect(colors().map({ $0.name })).to(equal(["x", "one"]))
                expect(realm.objects(RTag.self).filter(.name("two", in: libraryId)).count).to(equal(0))

                // The tag of an item stays without its color
                perform(SetTagColorDbRequest(libraryId: libraryId, name: "x", color: nil, position: nil))
                expect(colors().map({ $0.name })).to(equal(["one"]))
                expect(tagNames(of: "AAAAAAAA")).to(equal(["x"]))
            }

            it("toggles a tag on items as desktop's number keys") {
                try! realm.write {
                    createItem("AAAAAAAA", tags: [("red", .manual)])
                    createItem("BBBBBBBB")
                    setColors([("red", "#FF6666"), ("blue", "#2EA8E5")])
                }

                // Not all have it: added to the others
                perform(ToggleTagOnItemsDbRequest(keys: ["AAAAAAAA", "BBBBBBBB"], libraryId: libraryId, tagName: "red"))
                expect(tagNames(of: "AAAAAAAA")).to(equal(["red"]))
                expect(tagNames(of: "BBBBBBBB")).to(equal(["red"]))

                // All have it: removed from all, and the colored tag stays
                perform(ToggleTagOnItemsDbRequest(keys: ["AAAAAAAA", "BBBBBBBB"], libraryId: libraryId, tagName: "red"))
                expect(tagNames(of: "AAAAAAAA")).to(beEmpty())
                expect(tagNames(of: "BBBBBBBB")).to(beEmpty())
                expect(colors().map({ $0.name })).to(equal(["red", "blue"]))

                // A colored tag which no item had
                perform(ToggleTagOnItemsDbRequest(keys: ["BBBBBBBB"], libraryId: libraryId, tagName: "blue"))
                expect(tagNames(of: "BBBBBBBB")).to(equal(["blue"]))
                expect(realm.objects(RTag.self).filter(.name("blue", in: libraryId)).count).to(equal(1))
            }

            it("removes the colored tags of items") {
                try! realm.write {
                    createItem("AAAAAAAA", tags: [("red", .manual), ("plain", .manual)])
                    setColors([("red", "#FF6666")])
                }

                perform(RemoveColoredTagsFromItemsDbRequest(keys: ["AAAAAAAA"], libraryId: libraryId))

                expect(tagNames(of: "AAAAAAAA")).to(equal(["plain"]))
                expect(hasTagChanges("AAAAAAAA")).to(beTrue())
                expect(colors().map({ $0.name })).to(equal(["red"]))
            }

            it("keeps colored tags without items when cleaning up") {
                try! realm.write {
                    setColors([("colored", "#FF6666")])
                    realm.add(RTag.create(name: "unused", libraryId: libraryId))
                }

                perform(CleanupUnusedTags())

                expect(realm.objects(RTag.self).filter(.name("colored", in: libraryId)).count).to(equal(1))
                expect(realm.objects(RTag.self).filter(.name("unused", in: libraryId)).count).to(equal(0))
            }

            it("keeps a colored tag when its last item loses it") {
                try! realm.write {
                    createItem("AAAAAAAA", tags: [("colored", .manual)])
                    setColors([("colored", "#FF6666")])
                }

                perform(EditTagsForItemDbRequest(key: "AAAAAAAA", libraryId: libraryId, tags: []))

                expect(tagNames(of: "AAAAAAAA")).to(beEmpty())
                expect(colors().map({ $0.name })).to(equal(["colored"]))
            }

            it("uploads changed colors of a group in desktop's format") {
                try! realm.write {
                    let group = RGroup()
                    group.identifier = 42
                    realm.add(group)
                    createItem("AAAAAAAA", tags: [("x", .manual)], in: groupId)
                }
                perform(SetTagColorDbRequest(libraryId: groupId, name: "x", color: "#FF6666", position: nil))

                let response = try! ReadUpdatedSettingsUpdateParametersDbRequest(libraryId: groupId).process(in: realm)
                expect(response.parameters.count).to(equal(1))
                let value = (response.parameters.first?["tagColors"] as? [String: Any])?["value"] as? [[String: String]]
                expect(value).to(equal([["name": "x", "color": "#FF6666"]]))
                expect(response.changeUuids["tagColors"]).to(equal([TagColorsSyncState.pendingToken(for: groupId)!]))

                // Nothing for other libraries
                let other = try! ReadUpdatedSettingsUpdateParametersDbRequest(libraryId: libraryId).process(in: realm)
                expect(other.parameters).to(beEmpty())
            }

            it("forgets an uploaded change only if no newer one came") {
                let first = TagColorsSyncState.markChanged(libraryId: libraryId)
                let second = TagColorsSyncState.markChanged(libraryId: libraryId)
                TagColorsSyncState.clear(libraryId: libraryId, token: first)
                expect(TagColorsSyncState.pendingToken(for: libraryId)).to(equal(second))
                TagColorsSyncState.clear(libraryId: libraryId, token: second)
                expect(TagColorsSyncState.pendingToken(for: libraryId)).to(beNil())
            }

            it("sends every changed setting in one request") {
                let request = UpdatesRequest(
                    libraryId: libraryId,
                    userId: 1,
                    objectType: .settings,
                    params: [["lastPageIndex_u_AAAAAAAA": ["value": 1]], ["tagColors": ["value": [["name": "x", "color": "#FF6666"]]]]],
                    version: 1
                )
                expect(request.parameters?.keys.sorted()).to(equal(["lastPageIndex_u_AAAAAAAA", "tagColors"]))
            }
        }

        describe("splitting pasted tags") {
            it("finds the delimiter as desktop does") {
                expect(TagSplitterView.pasteDelimiter(in: "history, politics")).to(equal(","))
                expect(TagSplitterView.pasteDelimiter(in: "a;b")).to(equal(";"))
                expect(TagSplitterView.pasteDelimiter(in: "single tag")).to(beNil())
                expect(TagSplitterView.pasteDelimiter(in: "ends with,")).to(beNil())
            }

            it("splits lines") {
                expect(TagSplitterView.lines(in: "one\n two \n\nthree\r\n")).to(equal(["one", "two", "three"]))
            }
        }
    }
}
