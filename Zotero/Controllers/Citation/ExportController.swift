//
//  ExportController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import UniformTypeIdentifiers
import WebKit

import CocoaLumberjackSwift
import RealmSwift
import RxSwift

/// A format items can be exported to: an export translator, such as BibTeX, RIS or Zotero RDF.
struct ExportFormat: Hashable {
    struct Option: Hashable {
        let key: String
        let defaultValue: Bool

        /// The name desktop shows for the option. Options desktop has no name for are shown by key, as on desktop.
        var title: String {
            switch key {
            case "exportNotes": return L10n.Export.Option.exportNotes
            case "exportFileData": return L10n.Export.Option.exportFiles
            case "includeAnnotations": return L10n.Export.Option.includeAnnotations
            case "useJournalAbbreviation": return L10n.Export.Option.useJournalAbbreviation
            case "includeAppLinks": return L10n.Export.Option.includeAppLinks
            default: return key
            }
        }
    }

    let id: String
    let label: String
    /// Extension of the exported file, without a dot. Empty for formats meant to be pasted, such as COinS.
    let fileExtension: String
    /// Whether the format is for notes (Note Markdown, Note HTML) rather than items.
    let isNoteFormat: Bool
    /// Whether the translator writes collections too (Zotero RDF, TEI…), so a collection or library export includes them.
    let exportsCollections: Bool
    /// Boolean options the translator declares, in the order desktop's export dialog lists them.
    let options: [Option]
    /// The text encoding the translator asks for, e.g. "UTF-8" or "UTF-8xBOM".
    let charset: String?

    static let zoteroRdfId = "14763d24-8ba0-45df-8f52-b8d1108e7ac9"
    static let bibtexId = "9cb70025-a888-4a29-a210-93ec52da40d4"
    static let noteMarkdownId = "1412e9e2-51e1-42ec-aa35-e036a895534b"
    static let noteHtmlId = "897a81c2-9f60-4bec-ae6b-85a5030b8be5"
    static let dublinCoreRdfId = "6e372642-ed9d-4934-b5d1-c11ac758ebb7"

    /// Whether Quick Copy can use the format for items: desktop leaves out note formats and the RDF formats meant for files.
    var isQuickCopyFormat: Bool {
        return !isNoteFormat && id != Self.zoteroRdfId && id != Self.dublinCoreRdfId
    }

    /// Options are listed by desktop in the order they first appear in its translators, sorted by label. These are the bundled ones.
    private static let optionOrder = ["exportNotes", "exportFileData", "includeAnnotations", "useJournalAbbreviation", "includeAppLinks"]

    /// Name desktop shows for the format. Note Markdown and Note HTML, which are offered only for notes, are "Markdown" and "HTML".
    var displayName: String {
        switch id {
        case Self.noteMarkdownId: return L10n.Export.Format.markdown
        case Self.noteHtmlId: return L10n.Export.Format.html
        default: return label
        }
    }

    init?(translator: RawTranslator) {
        guard let id = translator["translatorID"] as? String, let label = translator["label"] as? String else { return nil }
        let displayOptions = translator["displayOptions"] as? [String: Any] ?? [:]
        let configOptions = translator["configOptions"] as? [String: Any] ?? [:]

        self.id = id
        self.label = label
        fileExtension = translator["target"] as? String ?? ""
        isNoteFormat = Self.isTrue(configOptions["noteTranslator"])
        exportsCollections = Self.isTrue(configOptions["getCollections"])
        charset = displayOptions["exportCharset"] as? String

        // JSON objects lose their key order in Swift, so the order of the translator's own options comes from its header.
        let declaredOrder = Self.optionKeys(inHeaderOf: translator["code"] as? String ?? "")
        var keys = Self.optionOrder.filter({ displayOptions[$0] != nil })
        keys += declaredOrder.filter({ !keys.contains($0) && displayOptions[$0] != nil })
        keys += displayOptions.keys.sorted().filter({ !keys.contains($0) })
        var options: [Option] = []
        for key in keys {
            // Only true/false options are switches; JSON numbers would also cast to Bool.
            guard let raw = displayOptions[key], let value = raw as? Bool, CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID() else { continue }
            options.append(Option(key: key, defaultValue: value))
            // Desktop's dialog shows "Include Annotations" after "Export Files".
            if key == "exportFileData" && displayOptions["includeAnnotations"] == nil {
                options.append(Option(key: "includeAnnotations", defaultValue: false))
            }
        }
        self.options = options
    }

    private static func isTrue(_ value: Any?) -> Bool {
        if let value = value as? Bool { return value }
        if let value = value as? String { return value == "true" }
        if let value = value as? Int { return value != 0 }
        return false
    }

    private static func optionKeys(inHeaderOf code: String) -> [String] {
        guard let start = code.range(of: "\"displayOptions\""),
              let open = code.range(of: "{", range: start.upperBound..<code.endIndex),
              let close = code.range(of: "}", range: open.upperBound..<code.endIndex)
        else { return [] }
        let body = String(code[open.upperBound..<close.lowerBound])
        guard let expression = try? NSRegularExpression(pattern: "\"([^\"]+)\"\\s*:") else { return [] }
        return expression.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap { match in
            Range(match.range(at: 1), in: body).flatMap({ String(body[$0]) })
        }
    }
}

/// Exports items with export translators, as desktop's File ▸ Export and Quick Copy do.
final class ExportController {
    enum Scope {
        /// Selected items, in the order they're listed.
        case items(keys: [String], libraryId: LibraryIdentifier)
        /// The items of a collection. With a format that exports collections, its subcollections and their items too.
        case collection(key: String, libraryId: LibraryIdentifier)
        case library(LibraryIdentifier)

        var libraryId: LibraryIdentifier {
            switch self {
            case .items(_, let libraryId), .collection(_, let libraryId), .library(let libraryId):
                return libraryId
            }
        }
    }

    enum Error: Swift.Error {
        case webViewNotProvided
        case deinitialized
        case noItems
        case formatNotFound
    }

    weak var webViewProvider: WebViewProvider?
    private unowned let dbStorage: DbStorage
    private unowned let translatorsController: TranslatorsAndStylesController
    private let backgroundQueue: DispatchQueue
    private let backgroundScheduler: SerialDispatchQueueScheduler
    private var handler: ExportWebViewHandler?
    private var cachedFormats: [ExportFormat]?

    init(dbStorage: DbStorage, translatorsController: TranslatorsAndStylesController) {
        let queue = DispatchQueue(label: "org.zotero.ExportController.queue", qos: .userInitiated)
        self.dbStorage = dbStorage
        self.translatorsController = translatorsController
        backgroundQueue = queue
        backgroundScheduler = SerialDispatchQueueScheduler(queue: queue, internalSerialQueueName: "org.zotero.ExportController.scheduler")
    }

    // MARK: - Formats

    /// All export formats, sorted by name as in desktop's export dialog.
    func formats() -> Single<[ExportFormat]> {
        if let cachedFormats {
            return .just(cachedFormats)
        }
        return translatorsController.translators(types: .export)
            .map { translators in
                translators
                    .compactMap({ ExportFormat(translator: $0) })
                    .sorted(by: { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending })
            }
            .observe(on: MainScheduler.instance)
            .do(onSuccess: { [weak self] formats in
                self?.cachedFormats = formats
            })
    }

    /// Formats offered for `scope`. Like desktop, notes alone are exported with the note formats (Markdown first) and Zotero RDF,
    /// and anything else with every format but the note ones.
    func formats(for scope: Scope) -> Single<[ExportFormat]> {
        let onlyNotes: Single<Bool>
        switch scope {
        case .items(let keys, let libraryId):
            onlyNotes = Single.create { [weak self] subscriber in
                guard let self else {
                    subscriber(.failure(Error.deinitialized))
                    return Disposables.create()
                }
                do {
                    let items = try dbStorage.perform(request: ReadItemsWithKeysDbRequest(keys: Set(keys), libraryId: libraryId), on: backgroundQueue)
                    let result = !items.isEmpty && items.allSatisfy({ $0.rawType == ItemTypes.note || $0.rawType == ItemTypes.attachment })
                    items.first?.realm?.invalidate()
                    subscriber(.success(result))
                } catch let error {
                    subscriber(.failure(error))
                }
                return Disposables.create()
            }
            .subscribe(on: backgroundScheduler)

        case .collection, .library:
            onlyNotes = .just(false)
        }

        return Single.zip(formats(), onlyNotes)
            .map { formats, onlyNotes in
                guard onlyNotes else { return formats.filter({ !$0.isNoteFormat }) }
                let noteFormats = formats.filter({ $0.isNoteFormat }).sorted(by: { lhs, _ in lhs.id == ExportFormat.noteMarkdownId })
                return noteFormats + formats.filter({ $0.id == ExportFormat.zoteroRdfId })
            }
            .observe(on: MainScheduler.instance)
    }

    // MARK: - Export

    /// Exports `scope` with `format`.
    /// - parameter options: The translator's display options; nil for its defaults.
    /// - returns: The translator's output, as text.
    func export(_ scope: Scope, format: ExportFormat, options: [String: Any]?) -> Single<String> {
        let userId = Defaults.shared.userId
        return Single<[String: Any]>.create { [weak self] subscriber in
            guard let self else {
                subscriber(.failure(Error.deinitialized))
                return Disposables.create()
            }
            do {
                let request = ReadExportPayloadDbRequest(scope: scope, includesCollections: format.exportsCollections, userId: userId)
                let payload = try dbStorage.perform(request: request, on: backgroundQueue, invalidateRealm: true)
                if (payload["items"] as? [Any])?.isEmpty != false {
                    subscriber(.failure(Error.noItems))
                } else {
                    subscriber(.success(payload))
                }
            } catch let error {
                DDLogError("ExportController: can't read items - \(error)")
                subscriber(.failure(error))
            }
            return Disposables.create()
        }
        .subscribe(on: backgroundScheduler)
        .observe(on: MainScheduler.instance)
        .flatMap { [weak self] payload -> Single<String> in
            guard let self else { return .error(Error.deinitialized) }
            guard let handler = webViewHandler() else { return .error(Error.webViewNotProvided) }
            return handler.export(payload: payload, translatorId: format.id, options: options)
        }
        .observe(on: MainScheduler.instance)
        .do(onError: { [weak self] error in
            // A web view that failed to load is replaced on the next export.
            if error is ExportWebViewHandler.Error || error is WebViewHandler.Error {
                self?.resetWebView()
            }
        })
    }

    /// Exports `scope` and encodes the result as the translator asks, for a file.
    func exportData(_ scope: Scope, format: ExportFormat, options: [String: Any]?) -> Single<Data> {
        return export(scope, format: format, options: options).map { string in
            Self.data(from: string, charset: (options?["exportCharset"] as? String) ?? format.charset)
        }
    }

    /// Encodes the output of a translator in `charset`, as desktop's `Zotero.Translate.IO.Write` does.
    static func data(from string: String, charset: String?) -> Data {
        switch charset?.uppercased() {
        case "UTF-8XBOM":
            return Data([0xEF, 0xBB, 0xBF]) + Data(string.utf8)

        case let charset?:
            let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if encoding != kCFStringEncodingInvalidId,
               let data = string.data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)), allowLossyConversion: true) {
                return data
            }
            return Data(string.utf8)

        case nil:
            return Data(string.utf8)
        }
    }

    private func webViewHandler() -> ExportWebViewHandler? {
        if let handler {
            return handler
        }
        guard let webView = webViewProvider?.addWebView(configuration: nil) else { return nil }
        let handler = ExportWebViewHandler(webView: webView, translatorsController: translatorsController)
        self.handler = handler
        return handler
    }

    private func resetWebView() {
        handler?.removeFromSuperviewAsynchronously()
        handler = nil
    }
}

/// Reads what desktop's `Zotero.Translate.ItemGetter` would export, as records for `translation/export.js`.
private struct ReadExportPayloadDbRequest: DbResponseRequest {
    typealias Response = [String: Any]

    let scope: ExportController.Scope
    let includesCollections: Bool
    let userId: Int

    var needsWrite: Bool { return false }

    /// Fields that are attachment properties in desktop's JSON rather than item fields.
    private static let attachmentPropertyKeys: Set<String> = [
        FieldKeys.Item.Attachment.linkMode,
        FieldKeys.Item.Attachment.contentType,
        FieldKeys.Item.Attachment.charset,
        FieldKeys.Item.Attachment.filename,
        FieldKeys.Item.Attachment.path
    ]
    /// Fields desktop leaves out of its JSON outside of sync.
    private static let skippedKeys: Set<String> = [FieldKeys.Item.Attachment.md5, FieldKeys.Item.Attachment.mtime]

    func process(in database: Realm) throws -> [String: Any] {
        let libraryId = scope.libraryId
        let items: [RItem]
        var collections: [RCollection] = []
        let liveCollections = database.objects(RCollection.self).filter(.library(with: libraryId)).filter(.deleted(false)).filter(.isTrash(false))

        switch scope {
        case .items(let keys, _):
            let results = database.objects(RItem.self).filter(.keys(Set(keys), in: libraryId))
            let positions = Dictionary(keys.enumerated().map({ ($0.element, $0.offset) }), uniquingKeysWith: { first, _ in first })
            let listed = results.sorted(by: { (positions[$0.key] ?? Int.max) < (positions[$1.key] ?? Int.max) })
            // Desktop exports items in the order they were added, except notes alone, which keep the order of the list.
            if listed.allSatisfy({ $0.rawType == ItemTypes.note || $0.rawType == ItemTypes.attachment }) {
                items = listed
            } else {
                items = Self.sortedByAddition(listed)
            }

        case .collection(let key, _):
            guard let collection = liveCollections.filter(.key(key)).first else { return ["items": [Any]()] }
            var itemSet: [String: RItem] = [:]
            for item in Self.topLevelItems(of: collection) {
                itemSet[item.key] = item
            }
            if includesCollections {
                // Desktop exports the collection's subcollections (not the collection itself), with the items of all its descendants.
                collections = Self.children(of: key, in: liveCollections)
                for descendant in Self.descendants(of: key, in: liveCollections) {
                    for item in Self.topLevelItems(of: descendant) {
                        itemSet[item.key] = item
                    }
                }
            }
            items = Self.sortedByAddition(Array(itemSet.values))

        case .library:
            let results = database.objects(RItem.self)
                .filter(.items(for: libraryId))
                .filter(.isTrash(false))
                .filter(.item(notTypeIn: [ItemTypes.annotation]))
            items = Self.sortedByAddition(Array(results))
            if includesCollections {
                collections = liveCollections.filter({ $0.parentKey == nil }).sorted(by: Self.collectionOrder)
            }
        }

        // Desktop's item IDs are database row IDs. Here items are numbered in the order they were added, children included.
        var allItems = items
        for item in items {
            allItems.append(contentsOf: Self.children(of: item))
        }
        var itemIds: [String: Int] = [:]
        for item in Self.sortedByAddition(allItems) where itemIds[item.key] == nil {
            itemIds[item.key] = itemIds.count + 1
        }
        let collectionIds = Self.collectionIds(in: liveCollections)

        let libraryPath: String
        let libraryValue: Any
        switch libraryId {
        case .custom:
            libraryPath = "users/\(userId)"
            libraryValue = NSNull()

        case .group(let groupId):
            libraryPath = "groups/\(groupId)"
            libraryValue = groupId
        }

        let records = items.map({ record(for: $0, topLevel: true, itemIds: itemIds, libraryPath: libraryPath) })
        var payload: [String: Any] = ["items": records, "libraryID": libraryValue]
        if includesCollections {
            payload["collections"] = collections.map({
                Self.serialize(collection: $0, in: liveCollections, collectionIds: collectionIds, itemIds: itemIds, libraryValue: libraryValue)
            })
        }
        return payload
    }

    // MARK: - Items

    private func record(for item: RItem, topLevel: Bool, itemIds: [String: Int], libraryPath: String) -> [String: Any] {
        var record: [String: Any] = [
            "key": item.key,
            "version": item.version,
            "itemType": item.rawType,
            "itemID": itemIds[item.key] ?? 0,
            "uri": "http://zotero.org/\(libraryPath)/items/\(item.key)",
            "dateAdded": Formatter.iso8601.string(from: item.dateAdded),
            "dateModified": Formatter.iso8601.string(from: item.dateModified)
        ]

        var fields: [[String]] = []
        for field in item.fields {
            if Self.skippedKeys.contains(field.key) || field.baseKey == FieldKeys.Item.Annotation.position {
                continue
            }
            if item.rawType == ItemTypes.attachment && Self.attachmentPropertyKeys.contains(field.key) {
                record[field.key] = field.value
                continue
            }
            if field.key == FieldKeys.Item.note && (item.rawType == ItemTypes.note || item.rawType == ItemTypes.attachment) {
                record["note"] = field.value
                continue
            }
            fields.append([field.key, field.value])
        }
        record["fields"] = fields

        record["creators"] = Array(item.creators.sorted(byKeyPath: "orderId").map({ creator -> [String: Any] in
            if !creator.name.isEmpty {
                return ["name": creator.name, "creatorType": creator.rawType]
            }
            return ["firstName": creator.firstName, "lastName": creator.lastName, "creatorType": creator.rawType]
        }))
        if let parentKey = item.parent?.key {
            record["parentItem"] = parentKey
        }
        // Desktop lists tags in the order they were added on that computer, which sync doesn't keep, so by name
        let tags: [[String: Any]] = Array(item.tags)
            .compactMap { tag -> (name: String, type: Int)? in
                guard let name = tag.tag?.name else { return nil }
                return (name, tag.type.rawValue)
            }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            .map { ["tag": $0.name, "type": $0.type] }
        record["tags"] = tags
        if item.parent == nil {
            record["collections"] = Array(item.collections.filter(.deleted(false)).map({ $0.key }))
        }
        var relations: [String: Any] = [:]
        for relation in item.relations where !relation.urlString.isEmpty {
            let urls = relation.urlString.components(separatedBy: ";").filter({ !$0.isEmpty })
            relations[relation.type] = urls.count == 1 ? urls[0] : urls
        }
        record["relations"] = relations
        if item.inPublications {
            record["inPublications"] = true
        }
        if item.trash {
            record["deleted"] = true
        }

        if topLevel && item.rawType != ItemTypes.note && item.rawType != ItemTypes.attachment {
            let children = Self.children(of: item)
            record["attachments"] = children.filter({ $0.rawType == ItemTypes.attachment }).map({ self.record(for: $0, topLevel: false, itemIds: itemIds, libraryPath: libraryPath) })
            record["notes"] = children.filter({ $0.rawType == ItemTypes.note }).map({ self.record(for: $0, topLevel: false, itemIds: itemIds, libraryPath: libraryPath) })
        }
        return record
    }

    /// Notes and attachments of `item` not in the trash, sorted by title as desktop sorts them.
    private static func children(of item: RItem) -> [RItem] {
        return item.children
            .filter(.deleted(false))
            .filter(.isTrash(false))
            .filter(NSPredicate(format: "rawType IN %@", [ItemTypes.note, ItemTypes.attachment]))
            .sorted(by: { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending })
    }

    private static func topLevelItems(of collection: RCollection) -> [RItem] {
        return collection.items.filter({ !$0.deleted && !$0.trash && $0.parent == nil && $0.rawType != ItemTypes.annotation })
    }

    private static func sortedByAddition(_ items: [RItem]) -> [RItem] {
        return items.sorted(by: { lhs, rhs in
            if lhs.dateAdded != rhs.dateAdded {
                return lhs.dateAdded < rhs.dateAdded
            }
            return lhs.key < rhs.key
        })
    }

    // MARK: - Collections

    private static func collectionOrder(_ lhs: RCollection, _ rhs: RCollection) -> Bool {
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    private static func children(of key: String, in collections: Results<RCollection>) -> [RCollection] {
        return collections.filter({ $0.parentKey == key }).sorted(by: collectionOrder)
    }

    private static func descendants(of key: String, in collections: Results<RCollection>) -> [RCollection] {
        var result: [RCollection] = []
        for child in children(of: key, in: collections) {
            result.append(child)
            result.append(contentsOf: descendants(of: child.key, in: collections))
        }
        return result
    }

    private static func collectionIds(in collections: Results<RCollection>) -> [String: Int] {
        var ids: [String: Int] = [:]
        for collection in collections.sorted(by: { $0.key < $1.key }) {
            ids[collection.key] = ids.count + 1
        }
        return ids
    }

    /// Desktop's `Zotero.Collection#serialize(true)`: the collection with its subcollections and items, nested.
    private static func serialize(
        collection: RCollection,
        in collections: Results<RCollection>,
        collectionIds: [String: Int],
        itemIds: [String: Int],
        libraryValue: Any
    ) -> [String: Any] {
        let id = collectionIds[collection.key] ?? 0
        let childCollections = children(of: collection.key, in: collections)
        let childItems = topLevelItems(of: collection)
        return [
            "primary": ["collectionID": id, "libraryID": libraryValue, "key": collection.key] as [String: Any],
            "fields": ["name": collection.name, "parentKey": collection.parentKey.flatMap({ $0 as Any }) ?? false] as [String: Any],
            "childCollections": childCollections.map({ collectionIds[$0.key] ?? 0 }),
            "childItems": childItems.compactMap({ itemIds[$0.key] }),
            "descendents": descendents(of: collection, level: 1, in: collections, collectionIds: collectionIds, itemIds: itemIds)
        ]
    }

    /// Desktop's `Zotero.Collection#getDescendents(true)`: subcollections by name, each with its own descendants, then items.
    private static func descendents(of collection: RCollection, level: Int, in collections: Results<RCollection>, collectionIds: [String: Int], itemIds: [String: Int]) -> [[String: Any]] {
        let parentId = collectionIds[collection.key] ?? 0
        var result: [[String: Any]] = []
        for child in children(of: collection.key, in: collections) {
            result.append([
                "id": collectionIds[child.key] ?? 0,
                "name": child.name,
                "key": child.key,
                "type": "collection",
                "level": level,
                "parent": parentId,
                "children": descendents(of: child, level: level + 1, in: collections, collectionIds: collectionIds, itemIds: itemIds)
            ])
        }
        for item in topLevelItems(of: collection) {
            guard let id = itemIds[item.key] else { continue }
            result.append(["id": id, "key": item.key, "type": "item", "parent": parentId])
        }
        return result
    }
}

// MARK: - Quick Copy

/// Desktop's Quick Copy settings that use export translators: an export format for items instead of a style
/// (`export.quickCopy.setting` in `export=` mode), and the format notes are copied in (`export.noteQuickCopy.setting`).
enum QuickCopyFormat {
    enum Note: String, CaseIterable {
        /// Markdown as plain text and HTML as rich text, desktop's default.
        case markdownRichText
        case markdown
        case html

        var title: String {
            switch self {
            case .markdownRichText: return L10n.Export.Format.markdownRichText
            case .markdown: return L10n.Export.Format.markdown
            case .html: return L10n.Export.Format.html
            }
        }
    }

    /// Name of the export format Quick Copy uses, e.g. "BibTeX", or nil when it uses a citation style.
    static var exportFormatLabel: String? {
        guard !Defaults.shared.quickCopyExportTranslatorId.isEmpty, !Defaults.shared.quickCopyExportTranslatorLabel.isEmpty else { return nil }
        return Defaults.shared.quickCopyExportTranslatorLabel
    }

    static var note: Note {
        return Note(rawValue: Defaults.shared.noteQuickCopyFormat) ?? .markdownRichText
    }
}

extension ExportController {
    /// Copies items in the Quick Copy export format, like desktop's Copy Bibliography (⇧⌘C) when Quick Copy is set to BibTeX, for example.
    func copyInQuickCopyFormat(keys: [String], libraryId: LibraryIdentifier) -> Single<Void> {
        let id = Defaults.shared.quickCopyExportTranslatorId
        return formats()
            .flatMap { [weak self] formats -> Single<String> in
                guard let self else { return .error(Error.deinitialized) }
                guard let format = formats.first(where: { $0.id == id }) else { return .error(Error.formatNotFound) }
                return export(.items(keys: keys, libraryId: libraryId), format: format, options: nil)
            }
            .map { text in
                UIPasteboard.general.string = text.replacingOccurrences(of: "\r\n", with: "\n")
            }
    }

    /// Copies notes in the note Quick Copy format, as desktop's `Zotero_File_Interface.exportItemsToClipboard` does.
    func copyNotes(keys: [String], libraryId: LibraryIdentifier) -> Single<Void> {
        let scope = Scope.items(keys: keys, libraryId: libraryId)
        return formats()
            .flatMap { [weak self] formats -> Single<Void> in
                guard let self else { return .error(Error.deinitialized) }
                guard let markdown = formats.first(where: { $0.id == ExportFormat.noteMarkdownId }),
                      let html = formats.first(where: { $0.id == ExportFormat.noteHtmlId })
                else { return .error(Error.formatNotFound) }

                switch QuickCopyFormat.note {
                case .markdownRichText:
                    return export(scope, format: markdown, options: ["includeAppLinks": true])
                        .flatMap { [weak self] text -> Single<(String, String)> in
                            guard let self else { return .error(Error.deinitialized) }
                            return export(scope, format: html, options: ["includeAppLinks": false]).map({ (text, $0) })
                        }
                        .map { text, html in
                            UIPasteboard.general.setItems([[
                                UTType.plainText.identifier: text.replacingOccurrences(of: "\r\n", with: "\n"),
                                UTType.html.identifier: html.replacingOccurrences(of: "\r\n", with: "\n")
                            ]])
                        }

                case .markdown:
                    return export(scope, format: markdown, options: ["includeAppLinks": true]).map { text in
                        UIPasteboard.general.string = text.replacingOccurrences(of: "\r\n", with: "\n")
                    }

                case .html:
                    // Desktop copies the body of the document as text.
                    return export(scope, format: html, options: ["includeAppLinks": false]).map { text in
                        var body = text
                        if let start = text.range(of: "<body>"), let end = text.range(of: "</body>", options: .backwards), start.upperBound <= end.lowerBound {
                            body = String(text[start.upperBound..<end.lowerBound])
                        }
                        UIPasteboard.general.string = body.replacingOccurrences(of: "\r\n", with: "\n")
                    }
                }
            }
    }
}
