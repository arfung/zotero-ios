//
//  ModifyPdfPagesDbRequest.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

/// Records that the file of a PDF attachment was rewritten with pages rotated or deleted, as the desktop app does it (`Zotero.PDFWorker.rotatePages` and
/// `deletePages`). The new file is queued for upload. When pages were deleted, the annotations on them are deleted and those on later pages are moved to
/// their new page index.
struct ModifyPdfPagesDbRequest: DbRequest {
    let attachmentKey: String
    let libraryId: LibraryIdentifier
    let md5: String
    /// Modification time of the file in milliseconds.
    let mtime: Int
    let deletedPageIndexes: [Int]

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        guard let attachment = database.objects(RItem.self).uniqueObject(key: attachmentKey, libraryId: libraryId) else { return }

        set(value: md5, forKey: FieldKeys.Item.Attachment.md5, in: attachment)
        set(value: "\(mtime)", forKey: FieldKeys.Item.Attachment.mtime, in: attachment)
        attachment.attachmentNeedsSync = true
        attachment.changeType = .user

        guard !deletedPageIndexes.isEmpty else { return }
        let date = Date()
        for annotation in attachment.children.filter(.item(type: ItemTypes.annotation)).filter(.deleted(false)) {
            guard let field = annotation.fields.filter(.key(FieldKeys.Item.Annotation.Position.pageIndex)).first, let pageIndex = Int(field.value) else { continue }
            if deletedPageIndexes.contains(pageIndex) {
                annotation.deleted = true
                annotation.changeType = .user
                continue
            }
            let shift = deletedPageIndexes.filter({ $0 < pageIndex }).count
            guard shift > 0 else { continue }
            field.value = "\(pageIndex - shift)"
            field.changed = true
            annotation.dateModified = date
            annotation.changeType = .user
            annotation.changes.append(RObjectChange.create(changes: RItemChanges.fields))
        }
    }

    /// Sets a field which isn't submitted with the item, only with the upload of its file, so it isn't marked as changed.
    private func set(value: String, forKey key: String, in item: RItem) {
        if let field = item.fields.filter(.key(key)).first {
            field.value = value
            return
        }
        let field = RItemField()
        field.key = key
        field.value = value
        item.fields.append(field)
    }
}
