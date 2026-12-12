//
//  UpdatableObjectSpec.swift
//  ZoteroTests
//
//  Created by Michal Rentka on 29.06.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import RealmSwift
import Nimble
import Quick

final class UpdatableObjectSpec: QuickSpec {
    override class func spec() {
        describe("an item object") {
            var realm: Realm!

            beforeSuite {
                let config = Realm.Configuration(inMemoryIdentifier: "TestsRealmConfig")
                realm = try! Realm(configuration: config)
            }

            beforeEach {
                try! realm.write {
                    realm.deleteAll()
                }
            }

            context("with json position fields") {
                it("creates upload parameters properly") {
                    let key = "AAAAAAAA"

                    try! realm.write {
                        let item = RItem()
                        item.key = key
                        item.rawType = ItemTypes.annotation
                        item.dateAdded = Date()
                        item.dateModified = item.dateAdded
                        item.annotationSortIndex = "12312|1234|12312"
                        realm.add(item)

                        let changes: RItemChanges = [.type, .fields]
                        item.changes.append(RObjectChange.create(changes: changes))

                        let typeField = RItemField()
                        typeField.key = FieldKeys.Item.Annotation.type
                        typeField.value = "highlight"
                        item.fields.append(typeField)

                        let sortField = RItemField()
                        sortField.key = FieldKeys.Item.Annotation.sortIndex
                        sortField.value = item.annotationSortIndex
                        sortField.changed = true
                        item.fields.append(sortField)

                        let textField = RItemField()
                        textField.key = FieldKeys.Item.Annotation.text
                        textField.value = "Some text"
                        textField.changed = true
                        item.fields.append(textField)

                        let positionTypeField = RItemField()
                        positionTypeField.key = "type"
                        positionTypeField.value = "CssSelector"
                        positionTypeField.baseKey = FieldKeys.Item.Annotation.position
                        positionTypeField.changed = true
                        item.fields.append(positionTypeField)

                        let positionValueField = RItemField()
                        positionValueField.key = "value"
                        positionValueField.value = "#content > div > div:first-child > div:nth-child(3)"
                        positionValueField.baseKey = FieldKeys.Item.Annotation.position
                        item.fields.append(positionValueField)

                        let positionRefinedByField = RItemField()
                        positionRefinedByField.key = "refinedBy"
                        positionRefinedByField.value = "{\"type\": \"TextPositionSelector\",\"start\": 1536, \"end\": 1705}"
                        positionRefinedByField.baseKey = FieldKeys.Item.Annotation.position
                        item.fields.append(positionRefinedByField)
                    }

                    let item = realm.objects(RItem.self).first!

                    guard let parameters = item.updateParameters else {
                        fail("Parameters are nil")
                        return
                    }

                    expect(parameters["key"] as? String).to(equal(key))
                    expect(parameters["itemType"] as? String).to(equal(ItemTypes.annotation))
                    expect(parameters[FieldKeys.Item.Annotation.sortIndex] as? String).to(equal(item.annotationSortIndex))
                    expect(parameters[FieldKeys.Item.Annotation.text] as? String).to(equal("Some text"))

                    guard let rawPosition = parameters["annotationPosition"] as? String,
                          let position = try? JSONSerialization.jsonObject(with: rawPosition.data(using: .utf8)!) as? [String: Any] else {
                        fail("position missing")
                        return
                    }

                    expect(position["type"] as? String).to(equal("CssSelector"))
                    expect(position["value"] as? String).to(equal("#content > div > div:first-child > div:nth-child(3)"))

                    guard let refinedBy = position["refinedBy"] as? [String: Any] else {
                        fail("refinedBy missing")
                        return
                    }

                    expect(refinedBy["type"] as? String).to(equal("TextPositionSelector"))
                    expect(refinedBy["start"] as? Int).to(equal(1536))
                    expect(refinedBy["end"] as? Int).to(equal(1705))
                }
            }

            context("when a submitted change is marked as synced") {
                func createAttachment(withSubmittedChangeUuid submittedUuid: String) -> RItem {
                    let item = RItem()
                    item.key = "AAAAAAAA"
                    item.rawType = ItemTypes.attachment
                    item.customLibraryKey = .myLibrary
                    item.dateAdded = Date()
                    item.dateModified = item.dateAdded
                    realm.add(item)

                    let titleField = RItemField()
                    titleField.key = FieldKeys.Item.title
                    titleField.value = "resnet"
                    titleField.changed = true
                    item.fields.append(titleField)

                    let filenameField = RItemField()
                    filenameField.key = FieldKeys.Item.Attachment.filename
                    filenameField.value = "resnet.pdf"
                    filenameField.changed = true
                    item.fields.append(filenameField)

                    let change = RObjectChange.create(changes: RItemChanges.fields)
                    change.identifier = submittedUuid
                    item.changes.append(change)
                    return item
                }

                it("keeps the changed flags of fields edited after the submission was read") {
                    try! realm.write {
                        let item = createAttachment(withSubmittedChangeUuid: "submitted")
                        // Renamed while the submission was in flight.
                        item.fields.filter(.key(FieldKeys.Item.Attachment.filename)).first?.value = "He et al. - 2015.pdf"
                        item.changes.append(RObjectChange.create(changes: RItemChanges.fields))

                        item.deleteChanges(uuids: ["submitted"], database: realm)
                    }

                    let item = realm.objects(RItem.self).first!
                    expect(item.changedFields.contains(.fields)).to(beTrue())
                    expect(item.updateParameters?[FieldKeys.Item.Attachment.filename] as? String).to(equal("He et al. - 2015.pdf"))
                }

                it("clears the changed flags when no field change remains") {
                    try! realm.write {
                        let item = createAttachment(withSubmittedChangeUuid: "submitted")
                        item.changes.append(RObjectChange.create(changes: RItemChanges.parent))

                        item.deleteChanges(uuids: ["submitted"], database: realm)
                    }

                    let item = realm.objects(RItem.self).first!
                    expect(item.fields.filter("changed = true").count).to(equal(0))
                    expect(item.changedFields).to(equal(.parent))
                }
            }

            context("when renaming an attachment's file") {
                it("records a field change, so the new filename is submitted") {
                    try! realm.write {
                        let item = RItem()
                        item.key = "AAAAAAAA"
                        item.rawType = ItemTypes.attachment
                        item.customLibraryKey = .myLibrary
                        item.dateAdded = Date()
                        item.dateModified = item.dateAdded
                        realm.add(item)

                        let filenameField = RItemField()
                        filenameField.key = FieldKeys.Item.Attachment.filename
                        filenameField.value = "resnet.pdf"
                        item.fields.append(filenameField)
                    }

                    let change = try! realm.write {
                        try RenameAttachmentFilenameDbRequest(
                            key: "AAAAAAAA",
                            libraryId: .custom(.myLibrary),
                            filename: "He et al. - 2015.pdf",
                            contentType: "application/pdf",
                            schemaController: TestControllers.schemaController
                        ).process(in: realm)
                    }

                    let item = realm.objects(RItem.self).first!
                    expect(change?.oldName).to(equal("resnet.pdf"))
                    expect(item.changedFields.contains(.fields)).to(beTrue())
                    expect(item.updateParameters?[FieldKeys.Item.Attachment.filename] as? String).to(equal("He et al. - 2015.pdf"))
                }
            }

            context("when applying My Library last-read deletions") {
                it("throws and leaves the item's last-read value unchanged") {
                    let key = "AAAAAAAA"
                    let date = Date(timeIntervalSince1970: 1234)

                    try! realm.write {
                        let item = RItem()
                        item.key = key
                        item.rawType = ItemTypes.attachment
                        item.customLibraryKey = .myLibrary
                        item.dateAdded = Date()
                        item.dateModified = item.dateAdded
                        item.lastRead = date
                        item.updateEffectiveLastRead()
                        realm.add(item)
                    }

                    expect {
                        try realm.write {
                            try PerformLastReadDeletionsDbRequest(libraryId: .custom(.myLibrary), keys: [key]).process(in: realm)
                        }
                    }.to(throwError())

                    let item = realm.objects(RItem.self).first!
                    expect(item.lastRead).to(equal(date))
                    expect(item.effectiveLastRead).to(equal(date))
                }
            }

            context("when a newer remote version is stored over local changes") {
                let key = "MERGETST"

                func json(version: Int, dateModified: String, title: String, extra: String, tags: [String]) -> [String: Any] {
                    let data: [String: Any] = [
                        "key": key,
                        "version": version,
                        "itemType": "book",
                        "title": title,
                        "extra": extra,
                        "tags": tags.map({ ["tag": $0] }),
                        "collections": [String](),
                        "relations": [String: Any](),
                        "creators": [[String: Any]](),
                        "dateAdded": "2026-12-01T10:00:00Z",
                        "dateModified": dateModified
                    ]
                    return ["key": key, "version": version, "library": ["id": 0, "type": "user", "name": "Test"], "data": data]
                }

                func store(_ json: [String: Any], base: [String: Any]?) {
                    let response = try! ItemResponse(response: json, schemaController: TestControllers.schemaController)
                    let sources = base.flatMap({ base in ItemMergeSources(remoteJsons: [key: json], lastSyncedJson: { _ in base }) })
                    let request = StoreItemsDbResponseRequest(
                        responses: [response],
                        schemaController: TestControllers.schemaController,
                        dateParser: TestControllers.dateParser,
                        preferResponseData: true,
                        denyIncorrectCreator: false,
                        mergeSources: sources
                    )
                    try! realm.write {
                        _ = try request.process(in: realm)
                    }
                }

                func item() -> RItem {
                    return realm.objects(RItem.self).uniqueObject(key: key, libraryId: .custom(.myLibrary))!
                }

                func field(_ fieldKey: String) -> RItemField {
                    return item().fields.filter(.key(fieldKey)).first!
                }

                func editExtra(_ value: String, at date: String) {
                    try! realm.write {
                        let item = item()
                        let extra = item.fields.filter(.key(FieldKeys.Item.extra)).first!
                        extra.value = value
                        extra.changed = true
                        item.changes.append(RObjectChange.create(changes: RItemChanges.fields))
                        item.changeType = .user
                        item.dateModified = Formatter.iso8601.date(from: date)!
                    }
                }

                it("keeps a local field change which the remote didn't change and takes the remote changes") {
                    let base = json(version: 1, dateModified: "2026-12-10T10:00:00Z", title: "Base", extra: "", tags: [])
                    store(base, base: nil)
                    editExtra("local", at: "2026-12-11T10:00:00Z")

                    store(json(version: 2, dateModified: "2026-12-12T10:00:00Z", title: "Remote", extra: "", tags: []), base: base)

                    expect(item().version).to(equal(2))
                    expect(field(FieldKeys.Item.title).value).to(equal("Remote"))
                    expect(field(FieldKeys.Item.title).changed).to(beFalse())
                    expect(field(FieldKeys.Item.extra).value).to(equal("local"))
                    expect(field(FieldKeys.Item.extra).changed).to(beTrue())
                    expect(item().changedFields).to(equal(.fields))
                    expect(item().updateParameters?[FieldKeys.Item.extra] as? String).to(equal("local"))
                }

                it("applies a locally renamed tag to the remote tags") {
                    let base = json(version: 1, dateModified: "2026-12-10T10:00:00Z", title: "Base", extra: "", tags: ["Old", "Keep"])
                    store(base, base: nil)
                    try! realm.write {
                        let item = item()
                        realm.delete(item.tags.filter(.tagName("Old")))
                        let tag = RTag.create(name: "New", libraryId: .custom(.myLibrary))
                        realm.add(tag)
                        let typedTag = RTypedTag()
                        typedTag.type = .manual
                        realm.add(typedTag)
                        typedTag.item = item
                        typedTag.tag = tag
                        item.changes.append(RObjectChange.create(changes: RItemChanges.tags))
                        item.dateModified = Formatter.iso8601.date(from: "2026-12-11T10:00:00Z")!
                    }

                    // The remote removed "Old" (e.g. the tag was deleted on another device) and added "Remote".
                    store(json(version: 2, dateModified: "2026-12-12T10:00:00Z", title: "Base", extra: "", tags: ["Keep", "Remote"]), base: base)

                    expect(Set(item().tags.compactMap({ $0.tag?.name }))).to(equal(["New", "Keep", "Remote"]))
                    expect(item().changedFields).to(equal(.tags))
                }

                it("lets the later edit win when both changed the same field") {
                    let base = json(version: 1, dateModified: "2026-12-10T10:00:00Z", title: "Base", extra: "", tags: [])
                    store(base, base: nil)
                    editExtra("older local", at: "2026-12-11T10:00:00Z")
                    store(json(version: 2, dateModified: "2026-12-12T10:00:00Z", title: "Base", extra: "newer remote", tags: []), base: base)

                    expect(field(FieldKeys.Item.extra).value).to(equal("newer remote"))
                    expect(item().isChanged).to(beFalse())

                    let base2 = json(version: 2, dateModified: "2026-12-12T10:00:00Z", title: "Base", extra: "newer remote", tags: [])
                    editExtra("newer local", at: "2026-12-12T12:00:00Z")
                    store(json(version: 3, dateModified: "2026-12-12T11:00:00Z", title: "Base", extra: "older remote", tags: []), base: base2)

                    expect(field(FieldKeys.Item.extra).value).to(equal("newer local"))
                    expect(item().changedFields).to(equal(.fields))
                    expect(item().version).to(equal(3))
                }

                it("lets the remote win when the last synced version isn't known") {
                    let base = json(version: 1, dateModified: "2026-12-10T10:00:00Z", title: "Base", extra: "", tags: [])
                    store(base, base: nil)
                    editExtra("local", at: "2026-12-11T10:00:00Z")

                    store(json(version: 2, dateModified: "2026-12-12T10:00:00Z", title: "Remote", extra: "", tags: []), base: nil)

                    expect(field(FieldKeys.Item.extra).value).to(equal(""))
                    expect(item().isChanged).to(beFalse())
                }
            }
        }
    }
}
