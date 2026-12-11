//
//  ZoteroAppIntents.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import AppIntents
import UIKit
import UniformTypeIdentifiers
import WebKit

import CocoaLumberjackSwift
import RealmSwift
import RxSwift

// MARK: - Environment

enum ZoteroIntentError: Swift.Error, CustomLocalizedStringResourceConvertible {
    case notLoggedIn
    case noItems
    case itemsInSeveralLibraries
    case failed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notLoggedIn: return "Sign in to Zotero first."
        case .noItems: return "There are no items to cite or export."
        case .itemsInSeveralLibraries: return "Choose items from one library."
        case .failed: return "Zotero couldn’t finish this."
        }
    }
}

/// The app's controllers, once the app has opened the user's database. An intent can start the app, which takes a moment.
@MainActor
enum IntentEnvironment {
    static func controllers() async throws -> (Controllers, UserControllers) {
        for _ in 0..<100 {
            if let delegate = UIApplication.shared.delegate as? AppDelegate, let controllers = delegate.controllers, let userControllers = controllers.userControllers {
                return (controllers, userControllers)
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw ZoteroIntentError.notLoggedIn
    }

    static func read<Response>(_ dbStorage: DbStorage, _ block: @escaping (Realm) throws -> Response) throws -> Response {
        return try dbStorage.perform(request: ReadIntentDataDbRequest(block: block), on: .main)
    }
}

private struct ReadIntentDataDbRequest<Response>: DbResponseRequest {
    let block: (Realm) throws -> Response

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Response {
        return try block(database)
    }
}

/// Web views for citeproc and export translators when no screen of the app provides them, e.g. when an intent runs in the background.
final class HeadlessWebViewProvider: WebViewProvider {
    static let shared = HeadlessWebViewProvider()
    private let container = UIView()

    func addWebView(configuration: WKWebViewConfiguration?) -> WKWebView {
        let webView = configuration.flatMap({ WKWebView(frame: .zero, configuration: $0) }) ?? WKWebView()
        webView.isHidden = true
        container.addSubview(webView)
        return webView
    }
}

private extension PrimitiveSequence where Trait == SingleTrait {
    func asyncValue() async throws -> Element {
        return try await withCheckedThrowingContinuation { continuation in
            _ = subscribe(onSuccess: { continuation.resume(returning: $0) }, onFailure: { continuation.resume(throwing: $0) })
        }
    }
}

private let regularItemsPredicate = NSPredicate(format: "deleted = false AND trash = false AND parent = nil AND NOT rawType IN %@", [ItemTypes.note, ItemTypes.attachment, ItemTypes.annotation])

// MARK: - Items

struct ZoteroItemEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Zotero Item", numericFormat: "\(placeholder: .int) Zotero items")
    static let defaultQuery = ZoteroItemQuery()

    /// The path of the item's `zotero://select` link, e.g. "library/items/ABCD2345".
    let id: String
    let title: String
    let subtitle: String

    var link: ItemLink? {
        return ItemLink(path: id)
    }

    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(title)", subtitle: subtitle.isEmpty ? nil : "\(subtitle)", image: .init(systemName: "doc.text"))
    }

    init(link: ItemLink, title: String, subtitle: String) {
        id = link.path
        self.title = title
        self.subtitle = subtitle
    }

    init(item: RItem, libraryId: LibraryIdentifier) {
        let subtitle = ItemLink.creatorsAndYear(creatorSummary: item.creatorSummary, year: item.hasParsedYear ? item.parsedYear : nil)
        self.init(link: ItemLink(libraryId: libraryId, key: item.key), title: item.displayTitle, subtitle: subtitle)
    }
}

@available(iOS 18.0, *)
extension ZoteroItemEntity: IndexedEntity {}

struct ZoteroItemQuery: EntityStringQuery {
    private static let limit = 30

    @MainActor
    func entities(for identifiers: [String]) async throws -> [ZoteroItemEntity] {
        let (_, userControllers) = try await IntentEnvironment.controllers()
        let links = identifiers.compactMap(ItemLink.init(path:))
        return try IntentEnvironment.read(userControllers.dbStorage) { database in
            links.compactMap { link in
                database.objects(RItem.self).filter(.key(link.key, in: link.libraryId)).first.map({ ZoteroItemEntity(item: $0, libraryId: link.libraryId) })
            }
        }
    }

    @MainActor
    func entities(matching string: String) async throws -> [ZoteroItemEntity] {
        let (_, userControllers) = try await IntentEnvironment.controllers()
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return try IntentEnvironment.read(userControllers.dbStorage) { database in
            var results = database.objects(RItem.self).filter(regularItemsPredicate)
            for word in text.split(separator: " ") {
                let word = String(word)
                results = results.filter(
                    "displayTitle CONTAINS[c] %@ OR ANY creators.lastName CONTAINS[c] %@ OR ANY creators.firstName CONTAINS[c] %@ OR ANY creators.name CONTAINS[c] %@ OR ANY fields.value ==[c] %@",
                    word, word, word, word, word
                )
            }
            return Self.entities(from: results.sorted(byKeyPath: "dateModified", ascending: false))
        }
    }

    /// Recently modified items, offered when choosing an item.
    @MainActor
    func suggestedEntities() async throws -> [ZoteroItemEntity] {
        let (_, userControllers) = try await IntentEnvironment.controllers()
        return try IntentEnvironment.read(userControllers.dbStorage) { database in
            Self.entities(from: database.objects(RItem.self).filter(regularItemsPredicate).sorted(byKeyPath: "dateModified", ascending: false))
        }
    }

    private static func entities(from results: Results<RItem>) -> [ZoteroItemEntity] {
        return results.prefix(limit).compactMap { item in
            item.libraryId.map({ ZoteroItemEntity(item: item, libraryId: $0) })
        }
    }
}

// MARK: - Collections

struct ZoteroCollectionEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Zotero Collection"
    static let defaultQuery = ZoteroCollectionQuery()

    /// "library/collections/KEY" or "groups/123/collections/KEY".
    let id: String
    let name: String
    let libraryName: String

    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(name)", subtitle: "\(libraryName)", image: .init(systemName: "folder"))
    }

    var libraryIdAndKey: (LibraryIdentifier, String)? {
        let parts = id.split(separator: "/").map(String.init)
        if parts.count == 3, parts[0] == "library", parts[1] == "collections" {
            return (.custom(.myLibrary), parts[2])
        }
        if parts.count == 4, parts[0] == "groups", parts[2] == "collections", let groupId = Int(parts[1]) {
            return (.group(groupId), parts[3])
        }
        return nil
    }

    init(collection: RCollection, libraryId: LibraryIdentifier, libraryName: String) {
        switch libraryId {
        case .custom:
            id = "library/collections/\(collection.key)"

        case .group(let groupId):
            id = "groups/\(groupId)/collections/\(collection.key)"
        }
        name = collection.name
        self.libraryName = libraryName
    }
}

struct ZoteroCollectionQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [ZoteroCollectionEntity] {
        return try await collections().filter({ identifiers.contains($0.id) })
    }

    @MainActor
    func entities(matching string: String) async throws -> [ZoteroCollectionEntity] {
        return try await collections().filter({ $0.name.localizedCaseInsensitiveContains(string) })
    }

    @MainActor
    func suggestedEntities() async throws -> [ZoteroCollectionEntity] {
        return try await collections()
    }

    @MainActor
    private func collections() async throws -> [ZoteroCollectionEntity] {
        let (_, userControllers) = try await IntentEnvironment.controllers()
        return try IntentEnvironment.read(userControllers.dbStorage) { database in
            var groupNames: [Int: String] = [:]
            for group in database.objects(RGroup.self) {
                groupNames[group.identifier] = group.name
            }
            let collections = database.objects(RCollection.self).filter("deleted = false AND trash = false").sorted(byKeyPath: "name")
            return collections.compactMap { collection -> ZoteroCollectionEntity? in
                guard let libraryId = collection.libraryId else { return nil }
                let libraryName: String
                switch libraryId {
                case .custom:
                    libraryName = L10n.Libraries.myLibrary

                case .group(let groupId):
                    libraryName = groupNames[groupId] ?? ""
                }
                return ZoteroCollectionEntity(collection: collection, libraryId: libraryId, libraryName: libraryName)
            }
        }
    }
}

// MARK: - Styles and formats

struct CitationStyleEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Citation Style"
    static let defaultQuery = CitationStyleQuery()

    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(title)")
    }
}

struct CitationStyleQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [CitationStyleEntity] {
        return try await styles().filter({ identifiers.contains($0.id) })
    }

    /// Installed styles, as in Settings ▸ Cite.
    @MainActor
    func suggestedEntities() async throws -> [CitationStyleEntity] {
        return try await styles()
    }

    @MainActor
    private func styles() async throws -> [CitationStyleEntity] {
        let (controllers, _) = try await IntentEnvironment.controllers()
        return try IntentEnvironment.read(controllers.bundledDataStorage) { database in
            database.objects(RStyle.self).filter("installed = true").sorted(byKeyPath: "title").map({ CitationStyleEntity(id: $0.identifier, title: $0.title) })
        }
    }
}

struct ExportFormatEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Export Format"
    static let defaultQuery = ExportFormatQuery()

    /// The export translator's ID.
    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(title)")
    }
}

struct ExportFormatQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [ExportFormatEntity] {
        return try await formats().filter({ identifiers.contains($0.id) })
    }

    /// Formats for items, as the Export sheet lists them.
    @MainActor
    func suggestedEntities() async throws -> [ExportFormatEntity] {
        return try await formats()
    }

    @MainActor
    private func formats() async throws -> [ExportFormatEntity] {
        let (_, userControllers) = try await IntentEnvironment.controllers()
        let formats = try await userControllers.exportController.formats().asyncValue()
        return formats.filter({ !$0.isNoteFormat }).map({ ExportFormatEntity(id: $0.id, title: $0.displayName) })
    }
}

// MARK: - Citing

/// Items of the chosen items or collection, all in one library.
@MainActor
private func citableItems(items: [ZoteroItemEntity], collection: ZoteroCollectionEntity?, dbStorage: DbStorage) throws -> (keys: [String], libraryId: LibraryIdentifier) {
    if let collection, let (libraryId, key) = collection.libraryIdAndKey {
        let includeSubcollections = Defaults.shared.showSubcollectionItems
        let keys: [String] = try IntentEnvironment.read(dbStorage) { database in
            guard let rCollection = database.objects(RCollection.self).filter(.key(key, in: libraryId)).first else { return [] }
            var collections = [rCollection]
            if includeSubcollections {
                var queue = [rCollection.key]
                while let parentKey = queue.popLast() {
                    let children = database.objects(RCollection.self).filter(.library(with: libraryId)).filter("parentKey == %@ AND deleted = false AND trash = false", parentKey)
                    collections += children
                    queue += children.map({ $0.key })
                }
            }
            var seen = Set<String>()
            var keys: [String] = []
            for collection in collections {
                for item in collection.items.filter(regularItemsPredicate) where seen.insert(item.key).inserted {
                    keys.append(item.key)
                }
            }
            return keys
        }
        guard !keys.isEmpty else { throw ZoteroIntentError.noItems }
        return (keys, libraryId)
    }
    let links = items.compactMap({ $0.link })
    guard let libraryId = links.first?.libraryId else { throw ZoteroIntentError.noItems }
    guard links.allSatisfy({ $0.libraryId == libraryId }) else { throw ZoteroIntentError.itemsInSeveralLibraries }
    return (links.map({ $0.key }), libraryId)
}

/// Formats a citation or bibliography with citeproc, as HTML and plain text.
@MainActor
private func formatted(bibliography: Bool, keys: [String], libraryId: LibraryIdentifier, styleId: String, citationController: CitationController) async throws -> (html: String, text: String) {
    let provider: WebViewProvider = citationController.webViewProvider ?? HeadlessWebViewProvider.shared
    let session = try await citationController.startSession(
        for: keys,
        libraryId: libraryId,
        styleId: styleId,
        localeId: Defaults.shared.quickCopyLocaleId,
        webView: provider.addWebView(configuration: nil)
    ).asyncValue()
    defer {
        citationController.endSession(session)
    }
    if bibliography {
        let html = try await citationController.bibliography(for: session, format: .html(wrapped: false)).asyncValue()
        let text = try await citationController.bibliography(for: session, format: .text).asyncValue()
        return (html, text)
    }
    let html = try await citationController.citation(for: session, label: nil, locator: nil, omitAuthor: false, format: .html(wrapped: false), showInWebView: false).asyncValue()
    let text = try await citationController.citation(for: session, label: nil, locator: nil, omitAuthor: false, format: .text, showInWebView: false).asyncValue()
    return (html, text)
}

@MainActor
private func richText(html: String, text: String) -> AttributedString {
    let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue]
    guard let attributed = try? NSAttributedString(data: Data(html.utf8), options: options, documentAttributes: nil) else { return AttributedString(text) }
    return AttributedString(attributed)
}

struct GetCitationIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Citation"
    static let description = IntentDescription("Formats a citation of Zotero items in your Quick Copy style or another installed style.")

    @Parameter(title: "Items")
    var items: [ZoteroItemEntity]

    @Parameter(title: "Style", description: "Leave empty for the Quick Copy style.")
    var style: CitationStyleEntity?

    @Parameter(title: "Copy to Clipboard", default: false)
    var copyToClipboard: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Get citation of \(\.$items)") {
            \.$style
            \.$copyToClipboard
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<AttributedString> & ProvidesDialog {
        let (_, userControllers) = try await IntentEnvironment.controllers()
        let (keys, libraryId) = try citableItems(items: items, collection: nil, dbStorage: userControllers.dbStorage)
        let styleId = style?.id ?? Defaults.shared.quickCopyStyleId
        let output = try await formatted(bibliography: false, keys: keys, libraryId: libraryId, styleId: styleId, citationController: userControllers.citationController)
        if copyToClipboard {
            UIPasteboard.general.copy(html: output.html, plainText: output.text)
        }
        return .result(value: richText(html: output.html, text: output.text), dialog: "\(output.text)")
    }
}

struct GetBibliographyIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Bibliography"
    static let description = IntentDescription("Formats a bibliography of Zotero items or of a collection in your Quick Copy style or another installed style.")

    @Parameter(title: "Items")
    var items: [ZoteroItemEntity]?

    @Parameter(title: "Collection", description: "Used instead of items when chosen.")
    var collection: ZoteroCollectionEntity?

    @Parameter(title: "Style", description: "Leave empty for the Quick Copy style.")
    var style: CitationStyleEntity?

    @Parameter(title: "Copy to Clipboard", default: false)
    var copyToClipboard: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Get bibliography of \(\.$items)") {
            \.$collection
            \.$style
            \.$copyToClipboard
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<AttributedString> & ProvidesDialog {
        let (_, userControllers) = try await IntentEnvironment.controllers()
        let (keys, libraryId) = try citableItems(items: items ?? [], collection: collection, dbStorage: userControllers.dbStorage)
        let styleId = style?.id ?? Defaults.shared.quickCopyStyleId
        let output = try await formatted(bibliography: true, keys: keys, libraryId: libraryId, styleId: styleId, citationController: userControllers.citationController)
        if copyToClipboard {
            UIPasteboard.general.copy(html: output.html, plainText: output.text)
        }
        return .result(value: richText(html: output.html, text: output.text), dialog: "\(output.text)")
    }
}

struct ExportItemsIntent: AppIntent {
    static let title: LocalizedStringResource = "Export Items"
    static let description = IntentDescription("Exports Zotero items or a collection as BibTeX, RIS, CSL JSON or another format.")

    @Parameter(title: "Items")
    var items: [ZoteroItemEntity]?

    @Parameter(title: "Collection", description: "Used instead of items when chosen.")
    var collection: ZoteroCollectionEntity?

    @Parameter(title: "Format")
    var format: ExportFormatEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Export \(\.$items) as \(\.$format)") {
            \.$collection
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let (_, userControllers) = try await IntentEnvironment.controllers()
        let exportController = userControllers.exportController
        if exportController.webViewProvider == nil {
            exportController.webViewProvider = HeadlessWebViewProvider.shared
        }
        guard let exportFormat = try await exportController.formats().asyncValue().first(where: { $0.id == format.id }) else { throw ZoteroIntentError.failed }

        let scope: ExportController.Scope
        let name: String
        if let collection, let (libraryId, key) = collection.libraryIdAndKey {
            scope = .collection(key: key, libraryId: libraryId)
            name = collection.name
        } else {
            let (keys, libraryId) = try citableItems(items: items ?? [], collection: nil, dbStorage: userControllers.dbStorage)
            scope = .items(keys: keys, libraryId: libraryId)
            name = L10n.Export.exportedItems
        }
        let data = try await exportController.exportData(scope, format: exportFormat, options: nil).asyncValue()
        let ext = exportFormat.fileExtension.isEmpty ? "txt" : exportFormat.fileExtension
        let file = IntentFile(data: data, filename: name + "." + ext, type: UTType(filenameExtension: ext) ?? .plainText)
        return .result(value: file)
    }
}

// MARK: - Opening

struct OpenItemIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Item"
    static let description = IntentDescription("Shows a Zotero item in the app.")
    static let openAppWhenRun = true

    @Parameter(title: "Item")
    var target: ZoteroItemEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let link = target.link else { throw ZoteroIntentError.failed }
        _ = try await IntentEnvironment.controllers()
        // The app may still be showing its first screen.
        for _ in 0..<50 {
            let sceneDelegates = UIApplication.shared.connectedScenes.compactMap({ $0.delegate as? SceneDelegate })
            if sceneDelegates.contains(where: { $0.showScreen(for: link.selectURL) }) {
                return .result()
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw ZoteroIntentError.failed
    }
}

// MARK: - Shortcuts

struct ZoteroShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetCitationIntent(),
            phrases: ["Get a citation from \(.applicationName)", "Cite with \(.applicationName)"],
            shortTitle: "Get Citation",
            systemImageName: "quote.opening"
        )
        AppShortcut(
            intent: GetBibliographyIntent(),
            phrases: ["Get a bibliography from \(.applicationName)"],
            shortTitle: "Get Bibliography",
            systemImageName: "list.bullet.rectangle"
        )
        AppShortcut(
            intent: ExportItemsIntent(),
            phrases: ["Export items from \(.applicationName)"],
            shortTitle: "Export Items",
            systemImageName: "square.and.arrow.up.on.square"
        )
        AppShortcut(
            intent: OpenItemIntent(),
            phrases: ["Open an item in \(.applicationName)"],
            shortTitle: "Open Item",
            systemImageName: "doc.text"
        )
    }
}
