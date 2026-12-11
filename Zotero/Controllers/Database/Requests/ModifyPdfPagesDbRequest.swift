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
/// their new page index, with their sort index and page number label.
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
            var changes: RItemChanges = []
            // The part of an annotation spanning a page break which was on a deleted page is dropped, the rest of the annotation stays.
            if !annotation.nextPageRects.isEmpty && deletedPageIndexes.contains(pageIndex + 1) {
                database.delete(annotation.nextPageRects)
                changes.insert(.rects)
            }
            let shift = deletedPageIndexes.filter({ $0 < pageIndex }).count
            if shift > 0 {
                let newPageIndex = pageIndex - shift
                field.value = "\(newPageIndex)"
                field.changed = true
                updateSortIndex(of: annotation, to: newPageIndex, from: pageIndex)
                updatePageLabel(of: annotation, to: newPageIndex, from: pageIndex)
                changes.insert(.fields)
            }
            guard !changes.isEmpty else { continue }
            annotation.dateModified = date
            annotation.changeType = .user
            annotation.changes.append(RObjectChange.create(changes: changes))
        }
    }

    /// Replaces the page part of the sort index (`page|offset|top`), so that the annotation is sorted with the other annotations of its new page.
    private func updateSortIndex(of annotation: RItem, to newPageIndex: Int, from pageIndex: Int) {
        guard let field = annotation.fields.filter(.key(FieldKeys.Item.Annotation.sortIndex)).first else { return }
        var parts = field.value.components(separatedBy: "|")
        guard parts.count > 1, Int(parts[0]) == pageIndex else { return }
        parts[0] = String(format: "%05d", newPageIndex)
        field.value = parts.joined(separator: "|")
        field.changed = true
        annotation.annotationSortIndex = field.value
    }

    /// Updates the page label only if it was the page number, a custom page label of the new page can't be known here.
    private func updatePageLabel(of annotation: RItem, to newPageIndex: Int, from pageIndex: Int) {
        guard let field = annotation.fields.filter(.key(FieldKeys.Item.Annotation.pageLabel)).first, field.value == "\(pageIndex + 1)" else { return }
        field.value = "\(newPageIndex + 1)"
        field.changed = true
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
