//
//  HtmlEpubAnnotation.swift
//  Zotero
//
//  Created by Michal Rentka on 28.09.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct HtmlEpubAnnotation {
    let key: String
    let type: AnnotationType
    let pageLabel: String
    let position: [String: Any]
    let author: String
    let isAuthor: Bool
    let color: String
    let comment: String
    let text: String?
    let sortIndex: String
    let dateAdded: Date
    let dateModified: Date
    let tags: [Tag]
    /// `true` if the reader saved the annotation because only its text or comment changed. Its position may be out of date then, so it's not stored.
    var onlyTextOrComment: Bool = false

    func copy(comment: String) -> HtmlEpubAnnotation {
        return HtmlEpubAnnotation(
            key: key,
            type: type,
            pageLabel: pageLabel,
            position: position,
            author: author,
            isAuthor: isAuthor,
            color: color,
            comment: comment,
            text: text,
            sortIndex: sortIndex,
            dateAdded: dateAdded,
            dateModified: dateModified,
            tags: tags,
            onlyTextOrComment: onlyTextOrComment
        )
    }
}

extension HtmlEpubAnnotation {
    /// Size of the area of a PDF page covered by an image or ink annotation, which is the size of its preview.
    var previewSize: CGSize {
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude

        func add(x: CGFloat, y: CGFloat) {
            minX = min(minX, x)
            maxX = max(maxX, x)
            minY = min(minY, y)
            maxY = max(maxY, y)
        }

        if let rects = position["rects"] as? [[NSNumber]] {
            for rect in rects where rect.count == 4 {
                add(x: CGFloat(rect[0].doubleValue), y: CGFloat(rect[1].doubleValue))
                add(x: CGFloat(rect[2].doubleValue), y: CGFloat(rect[3].doubleValue))
            }
        }
        if let paths = position["paths"] as? [[NSNumber]] {
            for path in paths {
                for index in stride(from: 0, to: path.count - 1, by: 2) {
                    add(x: CGFloat(path[index].doubleValue), y: CGFloat(path[index + 1].doubleValue))
                }
            }
        }

        guard maxX >= minX, maxY >= minY else { return .zero }
        // Ink is drawn with a line width and a line has no area, so pad it like the reader does.
        let padding = type == .ink ? max(lineWidth ?? 0, 1) : 0
        return CGSize(width: maxX - minX + padding, height: maxY - minY + padding)
    }
}

extension HtmlEpubAnnotation: ReaderAnnotation {
    var lineWidth: CGFloat? {
        // Only ink annotations of a PDF have a width
        return (position[FieldKeys.Item.Annotation.Position.lineWidth] as? NSNumber).flatMap({ CGFloat($0.doubleValue) }) ?? 0
    }

    var fontSize: CGFloat? {
        return (position[FieldKeys.Item.Annotation.Position.fontSize] as? NSNumber).flatMap({ CGFloat($0.doubleValue) }) ?? 12
    }

    func author(displayName: String, username: String) -> String {
        return author
    }

    func isAuthor(currentUserId: Int) -> Bool {
        return isAuthor
    }

    func editability(currentUserId: Int, library: Library) -> AnnotationEditability {
        switch library.identifier {
        case .custom:
            return library.metadataEditable ? .editable : .notEditable

        case .group:
            if !library.metadataEditable {
                return .notEditable
            }
            return isAuthor ? .editable : .deletable
        }
    }
}
