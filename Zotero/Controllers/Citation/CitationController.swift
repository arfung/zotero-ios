//
//  CitationController.swift
//  Zotero
//
//  Created by Michal Rentka on 07.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

import CocoaLumberjackSwift
import RxSwift

private struct StyleData {
    let filename: String
    let defaultLocaleId: String?
    let supportsBibliography: Bool
    let isNoteStyle: Bool

    init(style: RStyle) {
        filename = style.dependency?.filename ?? style.filename
        defaultLocaleId = style.defaultLocale.isEmpty ? nil : style.defaultLocale
        supportsBibliography = style.supportsBibliography
        isNoteStyle = style.isNoteStyle
    }
}

@preconcurrency
class CitationController: NSObject {
    struct Session: Hashable {
        let id = UUID()
        /// Item keys in the order the user sees them. Citations and unsorted bibliographies keep this order.
        let itemIds: [String]
        let libraryId: LibraryIdentifier

        let styleXML: String
        let styleLocaleId: String
        let localeXML: String
        let supportsBibliography: Bool
        /// Note styles cite in footnotes, so a citation copied with a quotation is put in parentheses.
        let isNoteStyle: Bool
        /// Options passed to citeproc-js, matching desktop's `Zotero.Style.getCiteProc`.
        let engineOptions: String
        var itemsCSL: String
    }

    /// One source of a citation, with what desktop's citation dialog sets for it.
    struct CitedItem: Hashable {
        let key: String
        var label: String
        var locator: String
        var prefix: String
        var suffix: String
        var omitAuthor: Bool

        init(key: String, label: String = CitedItem.locatorLabels[0], locator: String = "", prefix: String = "", suffix: String = "", omitAuthor: Bool = false) {
            self.key = key
            self.label = label
            self.locator = locator
            self.prefix = prefix
            self.suffix = suffix
            self.omitAuthor = omitAuthor
        }

        /// CSL locator labels, as desktop offers them.
        static let locatorLabels: [String] = [
            "page", "book", "chapter", "column", "figure", "folio", "issue", "line", "note", "opus", "paragraph", "part", "section", "sub verbo", "verse", "volume"
        ]

        /// The citation item citeproc-js takes.
        var cslCitationItem: [String: Any] {
            var data: [String: Any] = ["id": CitationController.cslId(for: key), "suppress-author": omitAuthor]
            let locator = locator.trimmingCharacters(in: .whitespaces)
            if !locator.isEmpty {
                data["locator"] = locator
                data["label"] = label
            }
            if !prefix.isEmpty {
                data["prefix"] = prefix
            }
            if !suffix.isEmpty {
                data["suffix"] = suffix
            }
            return data
        }
    }

    enum Format {
        case html(wrapped: Bool)
        case text
        case rtf(wrapped: Bool)

        var rawValue: String {
            switch self {
            case .html:
                return "html"

            case .text:
                return "text"
                
            case .rtf:
                return "rtf"
            }
        }

        func formatted(result: String) -> String {
            switch self {
            case .rtf(wrapped: true):
                var newResult = result
                if !result.hasPrefix("{\\rtf") {
                    newResult = "{\\rtf\n" + newResult
                }
                if !result.hasSuffix("}") {
                    newResult += "\n}"
                }
                return newResult

            case .html(wrapped: true):
                var newResult = result
                if !result.hasPrefix("<html") {
                    newResult = #"<html><head><meta http-equiv="content-type" content="text/html; charset=utf-8"></head><body>"# + newResult
                }
                if !result.hasSuffix("</html>") {
                    newResult += "</body></html>"
                }
                return newResult

            default:
                return result
            }
        }
    }

    enum Error: Swift.Error {
        case webViewNotProvided
        case styleOrLocaleMissing
        case invalidSession
        case cantFindFile
        case invalidItemTypes
        case deinitialized
    }

    static let invalidItemTypes: Set<String> = [ItemTypes.attachment, ItemTypes.note]
    /// Item types whose URL desktop leaves out of citations when they have pages.
    private static let paperArticleTypes: Set<String> = ["journalArticle", "newspaperArticle", "magazineArticle"]
    private unowned let fileStorage: FileStorage
    private unowned let dbStorage: DbStorage
    private unowned let bundledDataStorage: DbStorage
    private let backgroundQueue: DispatchQueue
    private let backgroundScheduler: SerialDispatchQueueScheduler
    weak var webViewProvider: WebViewProvider?
    private var citationWebViewHandlerBySession: [Session: CitationWebViewHandler] = [:]

    init(fileStorage: FileStorage, dbStorage: DbStorage, bundledDataStorage: DbStorage) {
        let queue = DispatchQueue(label: "org.zotero.CitationController.queue", qos: .userInitiated)
        self.fileStorage = fileStorage
        self.dbStorage = dbStorage
        self.bundledDataStorage = bundledDataStorage
        backgroundQueue = queue
        backgroundScheduler = SerialDispatchQueueScheduler(queue: queue, internalSerialQueueName: "org.zotero.CitationController.scheduler")
        super.init()
    }

    // MARK: - Actions

    /// Starts citation session by creating a CitationWebViewHandler, that it's ready immediately for citation/bibliography generation.
    /// - parameter itemIds: Ids of items for which CSL will be generated, in the order they should be cited.
    /// - parameter libraryId: Library identifier of given items.
    /// - parameter styleId: Id of style to use for citation/bibliography generation.
    /// - parameter localeId: Id of locale to use for citation/bibliography generation.
    /// - parameter webView: Optional web view for theCitationWebViewHandler. If nil one from the web view provider is requested.
    /// - returns: Single with the session that is called when webView is fully loaded.
    func startSession(for itemIds: [String], libraryId: LibraryIdentifier, styleId: String, localeId: String, webView: WKWebView? = nil) -> Single<Session> {
        guard let webView = webView ?? webViewProvider?.addWebView(configuration: nil) else {
            return .error(Error.webViewNotProvided)
        }
        let citationWebViewHandler = CitationWebViewHandler(webView: webView)
        var isNoteStyle = false
        return Self.loadStyleData(controller: self, for: styleId)
            .subscribe(on: backgroundScheduler)
            .observe(on: backgroundScheduler)
            .flatMap { [weak self] styleData -> Single<(String, String, String, Bool)> in
                guard let self else { return .error(Error.deinitialized) }
                let styleLocaleId = styleData.defaultLocaleId ?? localeId
                isNoteStyle = styleData.isNoteStyle
                return Self.loadEncodedXmls(controller: self, styleFilename: styleData.filename, localeId: styleLocaleId).flatMap { .just(($0.0, styleLocaleId, $0.1, styleData.supportsBibliography)) }
            }
            .flatMap { styleXML, styleLocaleId, localeXML, supportsBibliography -> Single<(String, String, String, Bool, String, String)> in
                return Self.loadBundledFiles().flatMap { .just((styleXML, styleLocaleId, localeXML, supportsBibliography, $0, $1)) }
            }
            .flatMap { [weak self] styleXML, styleLocaleId, localeXML, supportsBibliography, schema, dateFormats -> Single<(String, String, String, Bool, String, String, String)> in
                guard let self else { return .error(Error.deinitialized) }
                return Self.loadItemJsons(controller: self, for: itemIds, libraryId: libraryId)
                    .flatMap { .just((styleXML, styleLocaleId, localeXML, supportsBibliography, schema, dateFormats, $0)) }
            }
            .flatMap { styleXML, styleLocaleId, localeXML, supportsBibliography, schema, dateFormats, itemJsons -> Single<(String, String, String, Bool, String)> in
                return citationWebViewHandler.getItemsCSL(from: itemJsons, schema: schema, dateFormats: dateFormats)
                    .flatMap { .just((styleXML, styleLocaleId, localeXML, supportsBibliography, $0)) }
            }
            .flatMap { styleXML, styleLocaleId, localeXML, supportsBibliography, itemCSL -> Single<Session> in
                let session = Session(
                    itemIds: itemIds,
                    libraryId: libraryId,
                    styleXML: styleXML,
                    styleLocaleId: styleLocaleId,
                    localeXML: localeXML,
                    supportsBibliography: supportsBibliography,
                    isNoteStyle: isNoteStyle,
                    engineOptions: WebViewEncoder.encodeAsJSONForJavascript(["automaticJournalAbbreviations": Defaults.shared.citeAutomaticJournalAbbreviations]),
                    itemsCSL: itemCSL
                )
                return .just(session)
            }
            .do(onSuccess: { [weak self] session in
                self?.citationWebViewHandlerBySession[session] = citationWebViewHandler
            })
            .observe(on: MainScheduler.instance)
    }

    /// Loads style data.
    /// - parameter styleId: Identifier of style
    /// - returns: Style data.
    private static func loadStyleData(controller: CitationController, for styleId: String) -> Single<StyleData> {
        return .create { [weak controller] subscriber in
            guard let controller else { return Disposables.create() }
            do {
                let style = try controller.bundledDataStorage.perform(request: ReadStyleDbRequest(identifier: styleId), on: controller.backgroundQueue)
                let data = StyleData(style: style)
                style.realm?.invalidate()
                subscriber(.success(data))
            } catch let error {
                DDLogError("CitationController: can't load style - \(error)")
                subscriber(.failure(Error.styleOrLocaleMissing))
            }
            return Disposables.create()
        }
    }

    private static func loadEncodedXmls(controller: CitationController, styleFilename: String, localeId: String) -> Single<(String, String)> {
        return .create { [weak controller] subscriber in
            guard let controller else { return Disposables.create() }
            guard let localeUrl = Bundle.main.url(forResource: "locales-\(localeId)", withExtension: "xml", subdirectory: "Bundled/locales") else {
                DDLogError("CitationController: can't load locale xml")
                subscriber(.failure(Error.styleOrLocaleMissing))
                return Disposables.create()
            }

            do {
                let localeData = try Data(contentsOf: localeUrl)
                let styleData = try controller.fileStorage.read(Files.style(filename: styleFilename))

                subscriber(.success((WebViewEncoder.encodeForJavascript(styleData), WebViewEncoder.encodeForJavascript(localeData))))
            } catch let error {
                DDLogError("CitationController: can't read locale or style - \(error)")
                subscriber(.failure(Error.styleOrLocaleMissing))
            }

            return Disposables.create()
        }
    }

    private static func loadBundledFiles() -> Single<(String, String)> {
        return .create { subscriber in
            guard let schemaPath = Bundle.main.path(forResource: "citation/utilities/resource/schema/global/schema", ofType: "json"),
                  let schemaData = try? Data(contentsOf: URL(fileURLWithPath: schemaPath))
            else {
                subscriber(.failure(Error.cantFindFile))
                return Disposables.create()
            }
            guard let dateFormatsPath = Bundle.main.path(forResource: "citation/utilities/resource/dateFormats", ofType: "json"),
                  let dateFormatsData = try? Data(contentsOf: URL(fileURLWithPath: dateFormatsPath))
            else {
                subscriber(.failure(Error.cantFindFile))
                return Disposables.create()
            }

            let encodedSchema = WebViewEncoder.encodeForJavascript(schemaData)
            let encodedFormats = WebViewEncoder.encodeForJavascript(dateFormatsData)
            subscriber(.success((encodedSchema, encodedFormats)))
            return Disposables.create()
        }
    }

    private static func loadItemJsons(controller: CitationController, for keys: [String], libraryId: LibraryIdentifier) -> Single<String> {
        return .create { [weak controller] subscriber in
            guard let controller else { return Disposables.create() }
            do {
                let items = try controller.dbStorage.perform(request: ReadItemsWithKeysDbRequest(keys: Set(keys), libraryId: libraryId), on: controller.backgroundQueue)
                    .filter(.item(notTypeIn: CitationController.invalidItemTypes))

                if items.isEmpty {
                    subscriber(.failure(Error.invalidItemTypes))
                    return Disposables.create()
                }

                // Keep the requested order: citeproc numbers unsorted bibliographies in the order items are registered.
                let positions = Dictionary(keys.enumerated().map({ ($0.element, $0.offset) }), uniquingKeysWith: { first, _ in first })
                let includePaperArticleURLs = Defaults.shared.citeIncludePaperArticleURLs
                let data = items
                    .sorted(by: { (positions[$0.key] ?? Int.max) < (positions[$1.key] ?? Int.max) })
                    .map({ data(for: $0, includePaperArticleURLs: includePaperArticleURLs) })

                items.first?.realm?.invalidate()

                subscriber(.success(WebViewEncoder.encodeAsJSONForJavascript(data)))
            } catch let error {
                DDLogError("CitationController: can't read items - \(error)")
                subscriber(.failure(error))
            }

            return Disposables.create()
        }

        func data(for item: RItem, includePaperArticleURLs: Bool) -> [String: Any] {
            var data: [String: Any] = [:]

            // Add all fields
            for field in item.fields {
                data[field.key] = field.value
            }

            // Like desktop (`Zotero.Cite.System.retrieveItem`), leave out the URL and access date of printed articles that have pages,
            // unless the user asked for them in Cite settings.
            if !includePaperArticleURLs,
               CitationController.paperArticleTypes.contains(item.rawType),
               let pages = data[FieldKeys.Item.pages] as? String, !pages.isEmpty {
                data[FieldKeys.Item.url] = nil
                data[FieldKeys.Item.accessDate] = nil
            }

            // Add creators
            var creators: [[String: Any]] = []
            for rCreator in item.creators.sorted(byKeyPath: "orderId") {
                var creator: [String: Any] = ["creatorType": rCreator.rawType]
                if !rCreator.name.isEmpty {
                    creator["name"] = rCreator.name
                } else {
                    creator["firstName"] = rCreator.firstName
                    creator["lastName"] = rCreator.lastName
                }
                creators.append(creator)
            }
            data["creators"] = creators

            // Add relations
            var relations: [[String: Any]] = []
            for rRelation in item.relations {
                guard !rRelation.urlString.isEmpty else { continue }

                let urls = rRelation.urlString.components(separatedBy: ";").filter({ !$0.isEmpty })
                var relation: [String: Any] = [:]

                if urls.count == 1, let url = urls.first {
                    relation[rRelation.type] = url
                } else {
                    relation[rRelation.type] = urls
                }
                relations.append(relation)
            }
            data["relations"] = relations

            // Add remaining data
            data["key"] = item.key
            data["itemType"] = item.rawType
            data["version"] = item.version
            if let key = item.parent?.key {
                data["parentItem"] = key
            }
            data["dateAdded"] = Formatter.iso8601.string(from: item.dateAdded)
            data["dateModified"] = Formatter.iso8601.string(from: item.dateModified)
            data["uri"] = "https://www.zotero.org/\(item.key)"
            data["inPublications"] = item.inPublications
            data["collections"] = [] as [Any]
            data["tags"] = [] as [Any]

            return data
        }
    }

    // MARK: - Style previews

    /// A sample citation and bibliography entry in one style, shown under the style's name in style lists.
    struct StylePreview: Equatable {
        let citation: String
        let bibliography: String?

        /// The citation, and the bibliography entry when it says more than the citation does (as in note styles, whose citation is a full note).
        var text: String {
            guard let bibliography, !bibliography.isEmpty, bibliography != citation else { return citation }
            return citation + "\n" + bibliography
        }
    }

    /// Key of the built-in item that previews are made from when no item is selected.
    private static let previewItemKey = "PREVIEW1"

    /// A journal article, as Zotero item JSON, that previews are made from when no item is selected.
    private static var previewItemJson: String {
        let item: [String: Any] = [
            "key": previewItemKey,
            "version": 0,
            "itemType": "journalArticle",
            "title": "An adaptable metric shapes perceptual space",
            "creators": [
                ["creatorType": "author", "firstName": "Rumi", "lastName": "Hisakata"],
                ["creatorType": "author", "firstName": "Shin'ya", "lastName": "Nishida"],
                ["creatorType": "author", "firstName": "Alan", "lastName": "Johnston"]
            ],
            "publicationTitle": "Current Biology",
            "journalAbbreviation": "Curr Biol",
            "volume": "26",
            "issue": "14",
            "pages": "1911-1915",
            "date": "2016-07-25",
            "DOI": "10.1016/j.cub.2016.05.047",
            "language": "en",
            "relations": [] as [Any],
            "collections": [] as [Any],
            "tags": [] as [Any],
            "uri": cslId(for: previewItemKey)
        ]
        return WebViewEncoder.encodeAsJSONForJavascript([item])
    }

    /// Renders a preview in each of the given styles, one after another, from the given item or, without one, from a built-in journal article.
    /// Styles that can't be rendered are skipped. The web view used is removed when the observable completes or is disposed of.
    func stylePreviews(for styleIds: [String], itemKey: String?, libraryId: LibraryIdentifier?, localeId: String) -> Observable<(String, StylePreview)> {
        guard !styleIds.isEmpty else { return .empty() }
        guard let webView = webViewProvider?.addWebView(configuration: nil) else { return .error(Error.webViewNotProvided) }
        let handler = CitationWebViewHandler(webView: webView)
        let engineOptions = WebViewEncoder.encodeAsJSONForJavascript(["automaticJournalAbbreviations": Defaults.shared.citeAutomaticJournalAbbreviations])

        return Self.loadBundledFiles()
            .flatMap { [weak self] schema, dateFormats -> Single<(String, String, String, String)> in
                guard let self else { return .error(Error.deinitialized) }
                let sample: (String, String, String, String) = (schema, dateFormats, Self.previewItemJson, Self.previewItemKey)
                guard let itemKey, let libraryId else { return .just(sample) }
                // Notes and attachments can't be cited, so the sample stands in for them.
                return Self.loadItemJsons(controller: self, for: [itemKey], libraryId: libraryId)
                    .flatMap { .just((schema, dateFormats, $0, itemKey)) }
                    .catchAndReturn(sample)
            }
            .subscribe(on: backgroundScheduler)
            .observe(on: MainScheduler.instance)
            .flatMap { schema, dateFormats, itemJsons, citedKey -> Single<(String, String)> in
                return handler.getItemsCSL(from: itemJsons, schema: schema, dateFormats: dateFormats).flatMap { .just(($0, citedKey)) }
            }
            .asObservable()
            .flatMap { [weak self] itemsCSL, citedKey -> Observable<(String, StylePreview)> in
                guard let self else { return .empty() }
                let citationData = WebViewEncoder.encodeAsJSONForJavascript(["citationItems": [["id": Self.cslId(for: citedKey)]], "properties": ["unsorted": false]] as [String: Any])
                return .concat(styleIds.map({ preview(styleId: $0, itemsCSL: itemsCSL, citationData: citationData) }))
            }
            .do(onDispose: {
                handler.removeFromSuperviewAsynchronously()
            })

        func preview(styleId: String, itemsCSL: String, citationData: String) -> Observable<(String, StylePreview)> {
            return Self.loadStyleData(controller: self, for: styleId)
                .flatMap { [weak self] styleData -> Single<(String, String, String, Bool)> in
                    guard let self else { return .error(Error.deinitialized) }
                    let styleLocaleId = styleData.defaultLocaleId ?? localeId
                    return Self.loadEncodedXmls(controller: self, styleFilename: styleData.filename, localeId: styleLocaleId)
                        .flatMap { .just(($0.0, styleLocaleId, $0.1, styleData.supportsBibliography)) }
                }
                .subscribe(on: backgroundScheduler)
                .observe(on: MainScheduler.instance)
                .flatMap { styleXML, styleLocaleId, localeXML, supportsBibliography -> Single<StylePreview> in
                    let citation = handler.getCitation(
                        itemsCSL: itemsCSL,
                        itemsData: citationData,
                        styleXML: styleXML,
                        localeId: styleLocaleId,
                        localeXML: localeXML,
                        engineOptions: engineOptions,
                        format: Format.text.rawValue,
                        showInWebView: false
                    )
                    guard supportsBibliography else {
                        return citation.flatMap { .just(StylePreview(citation: cleaned($0), bibliography: nil)) }
                    }
                    return citation.flatMap { citation in
                        return handler.getBibliography(
                            itemsCSL: itemsCSL,
                            styleXML: styleXML,
                            localeId: styleLocaleId,
                            localeXML: localeXML,
                            engineOptions: engineOptions,
                            format: Format.text.rawValue
                        )
                        .flatMap { .just(StylePreview(citation: cleaned(citation), bibliography: cleaned($0))) }
                    }
                }
                .map { (styleId, $0) }
                .asObservable()
                .catch { error in
                    DDLogWarn("CitationController: can't preview \(styleId) - \(error)")
                    return .empty()
                }
        }

        func cleaned(_ text: String) -> String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Cleans up after citeproc-js is finished. Should be called when all requests are called.
    func endSession(_ session: Session) {
        citationWebViewHandlerBySession.removeValue(forKey: session)?.removeFromSuperviewAsynchronously()
    }

    /// Changes the items of a session, keeping its style and web view, e.g. when a source is added to a citation.
    /// - returns: Single with the new session, which replaces the given one.
    func updateSession(_ session: Session, itemIds: [String]) -> Single<Session> {
        guard let citationWebViewHandler = citationWebViewHandlerBySession[session] else { return .error(Error.invalidSession) }
        return Self.loadBundledFiles()
            .subscribe(on: backgroundScheduler)
            .observe(on: backgroundScheduler)
            .flatMap { [weak self] schema, dateFormats -> Single<String> in
                guard let self else { return .error(Error.deinitialized) }
                return Self.loadItemJsons(controller: self, for: itemIds, libraryId: session.libraryId)
                    .flatMap { citationWebViewHandler.getItemsCSL(from: $0, schema: schema, dateFormats: dateFormats) }
            }
            .observe(on: MainScheduler.instance)
            .map { [weak self] itemsCSL -> Session in
                let newSession = Session(
                    itemIds: itemIds,
                    libraryId: session.libraryId,
                    styleXML: session.styleXML,
                    styleLocaleId: session.styleLocaleId,
                    localeXML: session.localeXML,
                    supportsBibliography: session.supportsBibliography,
                    isNoteStyle: session.isNoteStyle,
                    engineOptions: session.engineOptions,
                    itemsCSL: itemsCSL
                )
                if let self, let handler = citationWebViewHandlerBySession.removeValue(forKey: session) {
                    citationWebViewHandlerBySession[newSession] = handler
                }
                return newSession
            }
    }

    /// CSL JSON of the session's items by item key, as notes store it with their citations.
    func cslItems(for session: Session) -> [String: [String: Any]] {
        var encoded = session.itemsCSL
        if encoded.hasPrefix("'") && encoded.hasSuffix("'") && encoded.count >= 2 {
            encoded = String(encoded.dropFirst().dropLast())
        }
        guard let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
              let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return [:] }
        var result: [String: [String: Any]] = [:]
        for item in items {
            guard let id = item["id"] as? String, let key = id.split(separator: "/").last else { continue }
            result[String(key)] = item
        }
        return result
    }

    /// Id under which citeproc-js knows an item.
    static func cslId(for key: String) -> String {
        return "https://www.zotero.org/\(key)"
    }

    /// Generates a citation of the given sources, each with its own locator, prefix and suffix.
    /// - parameter keepSorted: Whether the style may sort the sources, as desktop's "Keep Sources Sorted" does. Otherwise they keep the given order.
    func citation(for session: Session, items: [CitedItem], keepSorted: Bool, format: Format, showInWebView: Bool) -> Single<String> {
        guard let citationWebViewHandler = citationWebViewHandlerBySession[session] else { return .error(Error.invalidSession) }
        let citation: [String: Any] = [
            "citationItems": items.map({ $0.cslCitationItem }),
            "properties": ["unsorted": !keepSorted]
        ]
        return citationWebViewHandler.getCitation(
            itemsCSL: session.itemsCSL,
            itemsData: WebViewEncoder.encodeAsJSONForJavascript(citation),
            styleXML: session.styleXML,
            localeId: session.styleLocaleId,
            localeXML: session.localeXML,
            engineOptions: session.engineOptions,
            format: format.rawValue,
            showInWebView: showInWebView
        )
        .flatMap({ .just(format.formatted(result: $0)) })
    }

    /// A quotation followed by its citation, as "Copy with Citation" puts it on the pasteboard. Note styles cite in footnotes, which
    /// plain text can't have, so their citation goes in parentheses instead, without its closing period.
    static func quotation(text: String, citation: String, isNoteStyle: Bool, format: Format) -> String {
        var citation = citation.trimmingCharacters(in: .whitespacesAndNewlines)
        if isNoteStyle {
            // Drops the note's closing period, which may come before a closing quote or closing tags, e.g. `“Title.”`
            citation = citation.replacingOccurrences(of: #"\.((?:[”’"']|</[a-z]+>)*)$"#, with: "$1", options: .regularExpression)
            citation = "(\(citation))"
        }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch format {
        case .html:
            return "“\(text.htmlEscaped)” \(citation)"

        case .rtf, .text:
            return "“\(text)” \(citation)"
        }
    }

    /// Generates citation preview for given citation session, in given format. Has to be called after session has started.
    /// - parameter itemIds: Ids of items of which citation is created.
    /// - parameter libraryId: Id of library for given items.
    /// - parameter label: Label for locator which should be used.
    /// - parameter locator: Locator value.
    /// - parameter omitAuthor: True if author should be suppressed, false otherwise.
    /// - parameter format: Format in which citation is generated.
    /// - parameter showInWebView: If true, shows generated result in webView body. If false, just returns generated result through handlers.
    /// - returns: Single with generated citation.
    func citation(for session: Session, itemIds: [String]? = nil, label: String?, locator: String?, omitAuthor: Bool, format: Format, showInWebView: Bool) -> Single<String> {
        guard let citationWebViewHandler = citationWebViewHandlerBySession[session] else { return .error(Error.invalidSession) }
        let itemIds = itemIds ?? session.itemIds
        let itemsData = itemsData(for: itemIds, label: label, locator: locator, omitAuthor: omitAuthor)
        return citationWebViewHandler.getCitation(
            itemsCSL: session.itemsCSL,
            itemsData: itemsData,
            styleXML: session.styleXML,
            localeId: session.styleLocaleId,
            localeXML: session.localeXML,
            engineOptions: session.engineOptions,
            format: format.rawValue,
            showInWebView: showInWebView
        )
        .flatMap({ .just(format.formatted(result: $0)) })

        func itemsData(for itemIds: [String], label: String?, locator: String?, omitAuthor: Bool) -> String {
            var itemsData: [[String: Any]] = []
            for key in itemIds {
                var data: [String: Any] = ["id": Self.cslId(for: key), "suppress-author": omitAuthor]
                if let value = label {
                    data["label"] = value
                }
                if let value = locator {
                    data["locator"] = value
                }
                itemsData.append(data)
            }
            return WebViewEncoder.encodeAsJSONForJavascript(itemsData)
        }
    }

    /// Bibliography happens once for session item(s). Seession starts, and when everything is loaded,
    /// appropriate js function is called and result is returned. When everything is finished, webView is removed from controller.
    /// - parameter itemIds: Ids of items of which bibliography is created.
    /// - parameter libraryId: Id of library for given items.
    /// - parameter format: Bibliography format to use for generation.
    /// - returns: Single which returns bibliography.
    func bibliography(for session: Session, format: Format) -> Single<String> {
        guard let citationWebViewHandler = citationWebViewHandlerBySession[session] else { return .error(Error.invalidSession) }
        if session.supportsBibliography {
            return citationWebViewHandler.getBibliography(
                itemsCSL: session.itemsCSL,
                styleXML: session.styleXML,
                localeId: session.styleLocaleId,
                localeXML: session.localeXML,
                engineOptions: session.engineOptions,
                format: format.rawValue
            )
            .flatMap({ .just(format.formatted(result: $0)) })
        }
        return numberedBibliography(for: session.itemIds, format: format).flatMap({ .just(format.formatted(result: $0)) })

        func numberedBibliography(for itemIds: [String], format: Format) -> Single<String> {
            let actions = itemIds.map({ citation(for: session, itemIds: [$0], label: nil, locator: nil, omitAuthor: false, format: format, showInWebView: false).asObservable() })

            return Observable.concat(actions)
                .reduce([]) { array, citation -> [String] in
                    var new = array
                    new.append(citation)
                    return new
                }
                .asSingle()
                .flatMap({ citations -> Single<String> in
                    return .just(formatBibliography(from: citations, to: format))
                })

            func formatBibliography(from citations: [String], to format: Format) -> String {
                switch format {
                case .html:
                    return "<ol>\n\t<li>" + citations.joined(separator: "</li>\n\t<li>") + "</li>\n</ol>"

                case .rtf:
                    let prefix = "{\\*\\listtable{\\list\\listtemplateid1\\listhybrid{\\listlevel\\levelnfc0\\levelnfcn0\\leveljc0\\leveljcn0\\levelfollow0\\levelstartat1" +
                                "\\levelspace360\\levelindent0{\\*\\levelmarker \\{decimal\\}.}{\\leveltext\\leveltemplateid1\\'02\\'00.;}{\\levelnumbers\\'01;}\\fi-360\\li720\\lin720 }" +
                                "{\\listname ;}\\listid1}}\n{\\*\\listoverridetable{\\listoverride\\listid1\\listoverridecount0\\ls1}}\n\\tx720\\li720\\fi-480\\ls1\\ilvl0\n"
                    return prefix + citations.enumerated().map({ "{\\listtext \($0.offset + 1).    }\($0.element)\\\n" }).joined()

                case .text:
                    return citations.enumerated().map({ "\($0.offset + 1). \($0.element)" }).joined(separator: "\r\n")
                }
            }
        }
    }
}
