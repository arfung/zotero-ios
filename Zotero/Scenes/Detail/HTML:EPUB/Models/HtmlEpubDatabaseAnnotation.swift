//
//  HtmlEpubDatabaseAnnotation.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 26/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import RealmSwift

/// Annotation stored in the database, read lazily from its `RItem`. The item should be frozen, so that the annotation keeps its values when the database changes.
struct HtmlEpubDatabaseAnnotation {
    let item: RItem
    let type: AnnotationType

    init?(item: RItem) {
        guard let type = AnnotationType(rawValue: item.annotationType) else {
            DDLogWarn("HtmlEpubDatabaseAnnotation: \(item.key) unknown annotation type \(item.annotationType)")
            return nil
        }
        self.item = item
        self.type = type
    }

    var author: String {
        return item.createdBy?.username ?? ""
    }

    /// Page of an annotation of a PDF, nil for annotations of HTML/EPUB documents.
    var pageIndex: Int? {
        return item.fields.filter(.key(FieldKeys.Item.Annotation.Position.pageIndex)).first.flatMap({ Int($0.value) })
    }
}

extension HtmlEpubDatabaseAnnotation: DatabaseReaderAnnotation {
    var lineWidth: CGFloat? {
        // Only ink annotations of a PDF have a width
        return positionValue(for: FieldKeys.Item.Annotation.Position.lineWidth) ?? 0
    }

    var color: String {
        return item.fieldValue(for: FieldKeys.Item.Annotation.color) ?? ""
    }

    var fontSize: CGFloat? {
        return positionValue(for: FieldKeys.Item.Annotation.Position.fontSize) ?? 12
    }

    private func positionValue(for key: String) -> CGFloat? {
        return (item.fields.filter(.key(key)).first?.value).flatMap(Double.init).flatMap({ CGFloat($0) })
    }

    func author(displayName: String, username: String) -> String {
        return author
    }
}

extension HtmlEpubDatabaseAnnotation {
    /// Position in the format the reader expects.
    var position: [String: Any] {
        var position: [String: Any] = [:]
        for field in item.fields where field.baseKey == FieldKeys.Item.Annotation.position {
            // Coerce to the type the reader expects, the same way `UpdatableObject.createAnnotationPosition` does.
            // PDF positions in particular carry a numeric `pageIndex`, which the reader can't use as a string.
            if let value = Int(field.value) {
                position[field.key] = value
            } else if let value = Double(field.value) {
                position[field.key] = value
            } else if let json = field.value.data(using: .utf8).flatMap({ try? JSONSerialization.jsonObject(with: $0, options: .allowFragments) }) {
                position[field.key] = json
            } else {
                position[field.key] = field.value
            }
        }

        // A PDF source position (standalone reading mode) keeps its rects (and `nextPageRects` of an annotation which
        // continues on the next page) in separate lists instead of fields, so that the rest of the app and the sync can use
        // them. Annotations of HTML/EPUB documents are anchored by selectors and have no rects, so this is skipped for them.
        if !item.rects.isEmpty {
            position[FieldKeys.Item.Annotation.Position.rects] = rectArray(from: item.rects)
        }
        if !item.nextPageRects.isEmpty {
            position[FieldKeys.Item.Annotation.Position.nextPageRects] = rectArray(from: item.nextPageRects)
        }

        if self.type == .ink && !item.paths.isEmpty {
            var pathArray: [[Double]] = []
            for path in item.paths.sorted(byKeyPath: "sortIndex") {
                pathArray.append(path.coordinates.sorted(byKeyPath: "sortIndex").map({ $0.value }))
            }
            position[FieldKeys.Item.Annotation.Position.paths] = pathArray
        }

        // Built as a plain array of arrays, the way `UpdatableObject.createAnnotationPosition` does it. Mapping the
        // Realm list directly leaves a value which can't be bridged, and serializing the annotation then throws.
        func rectArray(from rects: List<RRect>) -> [[Double]] {
            var rectArray: [[Double]] = []
            for rect in rects {
                rectArray.append([rect.minX, rect.minY, rect.maxX, rect.maxY])
            }
            return rectArray
        }

        return position
    }

    /// Size of the area of a PDF page covered by an image or ink annotation, which is the size of its preview.
    var previewSize: CGSize {
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude

        func add(x: Double, y: Double) {
            minX = min(minX, CGFloat(x))
            maxX = max(maxX, CGFloat(x))
            minY = min(minY, CGFloat(y))
            maxY = max(maxY, CGFloat(y))
        }

        for rect in item.rects {
            add(x: rect.minX, y: rect.minY)
            add(x: rect.maxX, y: rect.maxY)
        }
        for path in item.paths {
            let values = path.coordinates.sorted(byKeyPath: "sortIndex").map({ $0.value })
            for index in stride(from: 0, to: values.count - 1, by: 2) {
                add(x: values[index], y: values[index + 1])
            }
        }

        guard maxX >= minX, maxY >= minY else { return .zero }
        // Ink is drawn with a line width and a line has no area, so pad it like the reader does.
        let padding = type == .ink ? max(lineWidth ?? 0, 1) : 0
        return CGSize(width: maxX - minX + padding, height: maxY - minY + padding)
    }
}
