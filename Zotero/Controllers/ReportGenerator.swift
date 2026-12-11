//
//  ReportGenerator.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import RealmSwift

/// Generates desktop's HTML item report (`Zotero.Report.HTML`, reached by Generate Report from Items/Collection),
/// with desktop's default preferences: all child notes and attachments are listed under their parent item.
final class ReportGenerator {
    enum Scope {
        /// Selected items. Child items selected without their parent are listed under it.
        case items(keys: [String], libraryId: LibraryIdentifier)
        /// The items of a collection, with those of its subcollections when the items list shows them.
        case collection(key: String, libraryId: LibraryIdentifier)
    }

    enum Error: Swift.Error {
        case noItems
    }

    private let dbStorage: DbStorage
    private let schemaController: SchemaController
    private let queue: DispatchQueue

    init(dbStorage: DbStorage, schemaController: SchemaController) {
        self.dbStorage = dbStorage
        self.schemaController = schemaController
        queue = DispatchQueue(label: "org.zotero.ReportGenerator.queue", qos: .userInitiated)
    }

    /// Creates the report off the main queue and calls `completion` on the main queue with a complete HTML document.
    func report(for scope: Scope, completion: @escaping (Result<String, Swift.Error>) -> Void) {
        let includeSubcollections = Defaults.shared.showSubcollectionItems
        queue.async { [weak self] in
            guard let self else { return }
            let result: Result<String, Swift.Error>
            do {
                result = .success(try report(for: scope, includeSubcollections: includeSubcollections, on: queue))
            } catch let error {
                DDLogError("ReportGenerator: can't create report - \(error)")
                result = .failure(error)
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    /// The report as a complete HTML document, with desktop's report CSS inline.
    func report(for scope: Scope, includeSubcollections: Bool, on queue: DispatchQueue) throws -> String {
        let request = ReadReportEntriesDbRequest(scope: scope, includeSubcollections: includeSubcollections)
        let entries = try dbStorage.perform(request: request, on: queue, invalidateRealm: true)
        guard !entries.isEmpty else { throw Error.noItems }
        let body = entries.map({ html(for: $0) }).joined()
        return Self.document(body: body)
    }

    // MARK: - HTML

    static func document(body: String) -> String {
        return """
        <!DOCTYPE html>
        <html>
        \t<head>
        \t\t<meta http-equiv="Content-Type" content="text/html; charset=utf-8" />
        \t\t<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline' data:" />
        \t\t<meta name="viewport" content="width=device-width, initial-scale=1" />
        \t\t<title>\(escape(L10n.Report.title))</title>
        \t\t<style>\(ReportStyles.detail)</style>
        \t\t<style media="screen,projection">\(ReportStyles.screen)</style>
        \t\t<style media="print">\(ReportStyles.print)</style>
        \t</head>
        \t<body>
        \t\t<ul class="report combineChildItems">\(body)
        \t\t</ul>
        \t</body>
        </html>
        """
    }

    private func html(for entry: ReportEntry) -> String {
        var content = "\n\t\t\t<li id=\"item_\(entry.item.key)\" class=\"item \(entry.item.itemType)\">\n"
        if !entry.item.title.isEmpty {
            if entry.isMatch {
                content += "\t\t\t<h2>\(Self.escape(entry.item.title))</h2>\n"
            } else {
                content += "\t\t\t<h2 class=\"parentItem\">\(Self.escape(L10n.Report.parentItem)) <span class=\"title\">\(Self.escape(entry.item.title))</span></h2>\n"
            }
        }

        if entry.isMatch {
            content += metadataTable(for: entry.item)
            content += tagsList(for: entry.item)
            if let note = entry.item.note {
                content += "\n\t\t\t" + Self.noteHTML(note)
            }
        }

        if !entry.notes.isEmpty {
            if entry.isMatch {
                content += "\t\t\t\t<h3 class=\"notes\">\(Self.escape(L10n.Report.notes))</h3>\n"
            }
            content += "\t\t\t\t<ul class=\"notes\">\n"
            for note in entry.notes {
                content += "\t\t\t\t\t<li id=\"item_\(note.key)\">\n"
                content += Self.noteHTML(note.note ?? "")
                content += tagsList(for: note)
                content += "\t\t\t\t\t</li>\n"
            }
            content += "\t\t\t\t</ul>\n"
        }

        if !entry.attachments.isEmpty {
            content += "\t\t\t\t<h3 class=\"attachments\">\(Self.escape(L10n.Report.attachments))</h3>\n"
            content += "\t\t\t\t<ul class=\"attachments\">\n"
            for attachment in entry.attachments {
                content += "\t\t\t\t\t<li id=\"item_\(attachment.key)\">"
                content += Self.escape(attachment.title)
                content += tagsList(for: attachment)
                if let note = attachment.note, !note.isEmpty {
                    content += "\t\t\t\t\t\t<div class=\"note\">"
                    content += Self.noteHTML(note)
                    content += "\t\t\t\t\t</div>"
                }
                content += "\t\t\t\t\t</li>\n"
            }
            content += "\t\t\t\t</ul>\n"
        }

        if entry.isMatch && !entry.related.isEmpty {
            content += "\t\t\t\t<h3 class=\"related\">\(Self.escape(L10n.Report.related))</h3>\n"
            content += "\t\t\t\t<ul class=\"related\">\n"
            for related in entry.related {
                content += "\t\t\t\t\t<li id=\"item_\(related.key)\">\(Self.escape(related.title))</li>\n"
            }
            content += "\t\t\t\t</ul>\n"
        }

        content += "\t\t\t</li>\n\n"
        return content
    }

    /// Desktop's metadata table: item type, creators, then the item's fields in desktop's field order, then Date Added and Modified.
    private func metadataTable(for item: ReportItem) -> String {
        var hasRows = false
        var content = "\t\t\t\t<table>\n"
        content += "\t\t\t\t\t<tr>\n"
        content += "\t\t\t\t\t\t<th>\(Self.escape(fieldName("itemType", fallback: L10n.Report.itemType)))</th>\n"
        content += "\t\t\t\t\t\t<td>\(Self.escape(schemaController.localized(itemType: item.itemType) ?? item.itemType))</td>\n"
        content += "\t\t\t\t\t</tr>\n"

        for creator in item.creators {
            hasRows = true
            content += "\t\t\t\t\t<tr>\n"
            content += "\t\t\t\t\t\t<th class=\"\(creator.type)\">\(Self.escape(schemaController.localized(creator: creator.type) ?? creator.type))</th>\n"
            content += "\t\t\t\t\t\t<td>\(Self.escape(creator.name))</td>\n"
            content += "\t\t\t\t\t</tr>\n"
        }

        var rows = item.fields
            .filter({ !Self.skippedFields.contains($0.key) })
            .sorted(by: { Self.fieldPosition($0.key) < Self.fieldPosition($1.key) })
            .map({ ($0.key, $0.value) })
        rows.append(("dateAdded", Self.isoString(item.dateAdded)))
        rows.append(("dateModified", Self.isoString(item.dateModified)))

        for (key, rawValue) in rows {
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, let name = localizedFieldName(key) else { continue }
            hasRows = true
            let text: String
            if key == FieldKeys.Item.url, value.range(of: "^https?://", options: .regularExpression) != nil {
                text = "<a href=\"\(Self.escape(value))\">\(Self.escape(value))</a>"
            } else if key == FieldKeys.Item.doi {
                text = "<a href=\"\(Self.escape("http://doi.org/" + value))\">\(Self.escape(value))</a>"
            } else if key == FieldKeys.Item.accessDate || key == "dateAdded" || key == "dateModified" {
                text = Self.escape(Self.localDateString(value))
            } else {
                text = Self.escape(value)
            }
            content += "\t\t\t\t\t<tr>\n\t\t\t\t\t<th>\(Self.escape(name))</th>\n\t\t\t\t\t\t<td>\(text)</td>\n\t\t\t\t\t</tr>\n"
        }

        content += "\t\t\t\t</table>\n"
        return hasRows ? content : ""
    }

    private func tagsList(for item: ReportItem) -> String {
        guard !item.tags.isEmpty else { return "" }
        var content = "\t\t\t\t<h3 class=\"tags\">\(Self.escape(L10n.Report.tags))</h3>\n"
        content += "\t\t\t\t<ul class=\"tags\">\n"
        for tag in item.tags {
            content += "\t\t\t\t\t<li>\(Self.escape(tag))</li>\n"
        }
        content += "\t\t\t\t</ul>\n"
        return content
    }

    private func localizedFieldName(_ key: String) -> String? {
        switch key {
        case "dateAdded":
            return fieldName(key, fallback: L10n.Report.dateAdded)

        case "dateModified":
            return fieldName(key, fallback: L10n.Report.dateModified)

        default:
            // Desktop skips fields it has no name for.
            return schemaController.localized(field: key)
        }
    }

    private func fieldName(_ key: String, fallback: String) -> String {
        return schemaController.localized(field: key) ?? fallback
    }

    /// A note as desktop shows it: HTML when it looks like HTML, otherwise plain text in a paragraph that keeps its line breaks.
    private static func noteHTML(_ note: String) -> String {
        if note.range(of: "(<(p|ul|ol|div|a|br|b|i|u|strong|em( >))|&[a-z]+;|&#[0-9]+;)", options: .regularExpression) != nil {
            let cleaned = note.replacingOccurrences(of: "[\\u0000-\\u0008\\u000B\\u000C\\u000E-\\u001F\\u007F]", with: "", options: .regularExpression)
            return cleaned + "\n"
        }
        return "<p class=\"plaintext\">\(escape(note))</p>\n"
    }

    static func escape(_ string: String) -> String {
        var result = ""
        result.reserveCapacity(string.count)
        for scalar in string.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#039;"
            case "\u{0}"..."\u{8}", "\u{B}", "\u{C}", "\u{E}"..."\u{1F}", "\u{FFFE}", "\u{FFFF}": result += "\u{2B1A}"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    // MARK: - Fields and dates

    /// Fields desktop leaves out of the table: shown elsewhere, or attachment properties.
    private static let skippedFields: Set<String> = [
        FieldKeys.Item.title,
        FieldKeys.Item.note,
        FieldKeys.Item.Attachment.linkMode,
        FieldKeys.Item.Attachment.contentType,
        FieldKeys.Item.Attachment.charset,
        FieldKeys.Item.Attachment.path,
        FieldKeys.Item.Attachment.filename,
        FieldKeys.Item.Attachment.md5,
        FieldKeys.Item.Attachment.mtime
    ]

    /// Desktop lists fields in the order of their IDs in its database, which follows the order fields were added to Zotero's schema.
    private static let fieldOrder: [String] = [
        "title", "abstractNote", "artworkMedium", "medium", "artworkSize", "date", "eventPlace", "DOI", "citationKey", "url", "accessDate", "archive",
        "archiveLocation", "shortTitle", "language", "libraryCatalog", "callNumber", "rights", "extra", "audioRecordingFormat", "seriesTitle", "volume",
        "numberOfVolumes", "label", "publisher", "place", "runningTime", "ISBN", "billNumber", "number", "code", "codeVolume", "section", "codePages", "pages",
        "legislativeBody", "authority", "session", "history", "blogTitle", "publicationTitle", "websiteType", "type", "ISSN", "series", "seriesNumber",
        "edition", "originalDate", "originalPublisher", "originalPlace", "format", "numPages", "bookTitle", "caseName", "court", "dateDecided",
        "docketNumber", "reporter", "reporterVolume", "firstPage", "versionNumber", "system", "company", "programmingLanguage", "proceedingsTitle",
        "conferenceName", "issue", "identifier", "repository", "repositoryLocation", "dictionaryTitle", "subject", "encyclopediaTitle", "distributor",
        "genre", "videoRecordingFormat", "forumTitle", "postType", "committee", "documentNumber", "interviewMedium", "partNumber", "partTitle",
        "seriesText", "journalAbbreviation", "PMID", "PMCID", "letterType", "manuscriptType", "institution", "mapType", "scale", "country", "assignee",
        "issuingAuthority", "patentNumber", "filingDate", "applicationNumber", "priorityNumbers", "issueDate", "priorityDate", "references",
        "legalStatus", "status", "episodeNumber", "audioFileType", "archiveID", "presentationType", "meetingName", "sessionTitle", "programTitle",
        "network", "reportNumber", "reportType", "organization", "nameOfAct", "codeNumber", "publicLawNumber", "dateEnacted", "thesisType",
        "university", "studio", "websiteTitle"
    ]
    private static let fieldPositions: [String: Int] = Dictionary(fieldOrder.enumerated().map({ ($0.element, $0.offset) }), uniquingKeysWith: { first, _ in first })

    /// Position of a field in desktop's order. Fields added to the schema later than this list come after, by name.
    private static func fieldPosition(_ key: String) -> Int {
        return fieldPositions[key] ?? fieldOrder.count
    }

    private static func isoString(_ date: Date) -> String {
        return ISO8601DateFormatter().string(from: date)
    }

    /// Accessed, Date Added and Modified in the user's local format, as desktop shows them.
    private static func localDateString(_ value: String) -> String {
        var date = ISO8601DateFormatter().date(from: value)
        if date == nil {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
                formatter.dateFormat = format
                if let parsed = formatter.date(from: value) {
                    date = parsed
                    break
                }
            }
        }
        guard let date else { return value }
        return DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .medium)
    }
}

// MARK: - Report data

/// One item of the report, read from the database.
struct ReportItem {
    struct Creator {
        let type: String
        let name: String
    }

    let key: String
    let itemType: String
    let title: String
    let sortTitle: String
    let creators: [Creator]
    let fields: [(key: String, value: String)]
    let tags: [String]
    let note: String?
    let dateAdded: Date
    let dateModified: Date

    init(item: RItem) {
        key = item.key
        itemType = item.rawType
        var title = ""
        var note: String?
        var fields: [(key: String, value: String)] = []
        for field in item.fields {
            switch field.key {
            case FieldKeys.Item.note:
                note = field.value

            default:
                if field.key == FieldKeys.Item.title || field.baseKey == FieldKeys.Item.title {
                    title = field.value
                }
                fields.append((field.key, field.value))
            }
        }
        // A note has no title field; desktop shows none for it either.
        self.title = item.rawType == ItemTypes.note ? "" : title
        self.note = note
        self.fields = fields
        sortTitle = item.sortTitle
        creators = item.creators.sorted(byKeyPath: "orderId").map { creator in
            let name = creator.name.isEmpty ? (creator.firstName + " " + creator.lastName).trimmingCharacters(in: .whitespaces) : creator.name
            return Creator(type: creator.rawType, name: name)
        }
        tags = item.tags.compactMap({ $0.tag?.name }).sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
        dateAdded = item.dateAdded
        dateModified = item.dateModified
    }
}

/// A top-level entry of the report: an item with the child notes and attachments listed under it.
struct ReportEntry {
    let item: ReportItem
    /// Whether the item was selected itself, rather than being the parent of selected child items.
    let isMatch: Bool
    let notes: [ReportItem]
    let attachments: [ReportItem]
    let related: [(key: String, title: String)]
}

private struct ReadReportEntriesDbRequest: DbResponseRequest {
    typealias Response = [ReportEntry]

    let scope: ReportGenerator.Scope
    let includeSubcollections: Bool

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> [ReportEntry] {
        let libraryId: LibraryIdentifier
        var selected: [RItem]
        switch scope {
        case .items(let keys, let _libraryId):
            libraryId = _libraryId
            selected = Array(database.objects(RItem.self).filter(.keys(Set(keys), in: libraryId)))

        case .collection(let key, let _libraryId):
            libraryId = _libraryId
            guard let collection = database.objects(RCollection.self).filter(.key(key, in: libraryId)).first else { return [] }
            var collections = [collection]
            if includeSubcollections {
                let all = database.objects(RCollection.self).filter(.library(with: libraryId)).filter(.deleted(false)).filter(.isTrash(false))
                collections += descendants(of: collection.key, in: all)
            }
            var seen = Set<String>()
            selected = []
            for collection in collections {
                for item in collection.items where seen.insert(item.key).inserted {
                    selected.append(item)
                }
            }
        }
        selected = selected.filter({ !$0.deleted && !$0.trash && $0.rawType != ItemTypes.annotation })

        // As desktop: selected child items are listed under their parent, and then only selected children are included.
        let selectedChildren = selected.filter({ $0.parent != nil })
        let includeAllChildren = selectedChildren.isEmpty
        var entries: [ReportEntry] = []
        var parentKeys = Set<String>()

        for item in selected where item.parent == nil {
            parentKeys.insert(item.key)
            let children: [RItem] = includeAllChildren ? liveChildren(of: item) : selectedChildren.filter({ $0.parent?.key == item.key })
            entries.append(entry(for: item, isMatch: true, children: children, libraryId: libraryId, database: database))
        }
        // Parents of selected children which weren't selected themselves.
        var otherParents: [String: (RItem, [RItem])] = [:]
        for child in selectedChildren {
            guard let parent = child.parent, !parentKeys.contains(parent.key) else { continue }
            otherParents[parent.key, default: (parent, [])].1.append(child)
        }
        for (parent, children) in otherParents.values {
            entries.append(entry(for: parent, isMatch: false, children: children, libraryId: libraryId, database: database))
        }

        return entries.sorted(by: { Self.compare($0.item, $1.item) })
    }

    private func entry(for item: RItem, isMatch: Bool, children: [RItem], libraryId: LibraryIdentifier, database: Realm) -> ReportEntry {
        let notes = children.filter({ $0.rawType == ItemTypes.note }).map(ReportItem.init).sorted(by: Self.compare)
        let attachments = children.filter({ $0.rawType == ItemTypes.attachment }).map(ReportItem.init).sorted(by: Self.compare)
        var related: [(String, String)] = []
        for relation in item.relations where relation.type == "dc:relation" {
            guard let key = relation.urlString.components(separatedBy: "/").last,
                  let relatedItem = database.objects(RItem.self).filter(.key(key, in: libraryId)).first,
                  !relatedItem.deleted
            else { continue }
            related.append((relatedItem.key, relatedItem.displayTitle))
        }
        return ReportEntry(item: ReportItem(item: item), isMatch: isMatch, notes: notes, attachments: attachments, related: related)
    }

    private func liveChildren(of item: RItem) -> [RItem] {
        return item.children.filter({ !$0.deleted && !$0.trash && ($0.rawType == ItemTypes.note || $0.rawType == ItemTypes.attachment) })
    }

    private func descendants(of key: String, in collections: Results<RCollection>) -> [RCollection] {
        var result: [RCollection] = []
        for child in collections.filter("parentKey == %@", key) {
            result.append(child)
            result += descendants(of: child.key, in: collections)
        }
        return result
    }

    /// Desktop sorts reports by title; a note's title is its text.
    private static func compare(_ lhs: ReportItem, _ rhs: ReportItem) -> Bool {
        let result = lhs.sortTitle.localizedCaseInsensitiveCompare(rhs.sortTitle)
        if result != .orderedSame {
            return result == .orderedAscending
        }
        return lhs.key < rhs.key
    }
}
