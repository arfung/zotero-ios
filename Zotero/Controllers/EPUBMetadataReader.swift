//
//  EPUBMetadataReader.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import ZIPFoundation

/// Reads what the desktop app's ebook recognizer uses to find metadata for an EPUB: an ISBN in the package metadata, a DOI or ISBN printed on
/// the copyright page or in the first sections, and the package metadata itself, which becomes a book item when no identifier finds one.
enum EPUBMetadataReader {
    struct Metadata {
        let isbn: String?
        let doi: String?
        /// Item data in the form translators return, made from the package metadata.
        let itemData: [String: Any]?
    }

    enum Error: Swift.Error {
        case missingPackage
    }

    /// Sections read when looking for a DOI or ISBN, as in the desktop app.
    private static let maxSections = 5
    /// Protects against decompressing unreasonably large entries.
    private static let maxEntrySize: UInt64 = 20 * 1024 * 1024
    private static let doiRegex = try! NSRegularExpression(pattern: #"\b10\.[0-9]{4,}/[^\s&"']*[^\s&"'.,]"#)

    static func read(from url: URL) throws -> Metadata {
        let archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
        guard let containerData = data(at: "META-INF/container.xml", in: archive),
              let packagePath = ContainerParser.packagePath(from: containerData),
              let packageData = data(at: packagePath, in: archive)
        else { throw Error.missingPackage }

        let package = PackageParser.parse(data: packageData)
        let packageDirectory = (packagePath as NSString).deletingLastPathComponent

        var isbn = package.identifiers.lazy.compactMap({ isbnFromIdentifier($0) }).first
        var doi: String?

        // Like the desktop app, look at the copyright page first, then at the first sections in reading order.
        var hrefs = package.copyrightPageHrefs
        let itemsById = Dictionary(package.items.map({ ($0.id, $0) }), uniquingKeysWith: { first, _ in first })
        hrefs += package.spine.prefix(maxSections).compactMap({ itemsById[$0]?.href })
        for href in unique(hrefs) {
            if isbn != nil && doi != nil { break }
            guard let path = resolve(href: href, relativeTo: packageDirectory), let data = data(at: path, in: archive) else { continue }
            let (text, links) = DocumentText.extract(from: data)
            if doi == nil {
                doi = dois(in: text).first ?? links.lazy.compactMap({ dois(in: $0).first }).first
            }
            if isbn == nil {
                isbn = ISBNParser.isbns(from: text.uppercased()).first
            }
        }

        return Metadata(isbn: isbn, doi: doi, itemData: itemData(from: package, isbn: isbn))
    }

    // MARK: - Metadata

    /// Item data made from the package metadata, which is what the desktop app gets from its RDF translator.
    private static func itemData(from package: PackageParser.Package, isbn: String?) -> [String: Any]? {
        guard let title = package.titles.first, !title.isEmpty else { return nil }
        var data: [String: Any] = ["itemType": "book", FieldKeys.Item.title: title]

        var creators: [[String: Any]] = []
        for creator in package.creators {
            guard let creatorType = creatorType(for: creator) else { continue }
            var creatorData = name(from: creator.fileAs ?? creator.name)
            creatorData["creatorType"] = creatorType
            creators.append(creatorData)
        }
        if !creators.isEmpty {
            data["creators"] = creators
        }

        if let date = package.dates.first {
            // Keep the date and drop a time, which the date parser doesn't expect.
            data[FieldKeys.Item.date] = date.components(separatedBy: "T").first ?? date
        }
        if let publisher = package.publishers.first {
            data[FieldKeys.Item.publisher] = publisher
        }
        if let language = package.languages.first {
            data[FieldKeys.Item.language] = language
        }
        if let rights = package.rights.first {
            data["rights"] = rights
        }
        if let description = package.descriptions.first {
            let abstract = DocumentText.extract(from: Data(description.utf8)).text
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !abstract.isEmpty {
                data[FieldKeys.Item.abstract] = abstract
            }
        }
        if let isbn {
            data["ISBN"] = isbn
        }
        let tags = unique(package.subjects.filter({ !$0.isEmpty })).map({ ["tag": $0, "type": 1] as [String: Any] })
        if !tags.isEmpty {
            data["tags"] = tags
        }
        return data
    }

    private static func creatorType(for creator: PackageParser.Creator) -> String? {
        switch creator.role?.lowercased() {
        case "edt":
            return "editor"

        case "trl":
            return "translator"

        case "bkp":
            // The book producer is usually the software which made the EPUB.
            return nil

        default:
            return creator.isContributor ? "contributor" : "author"
        }
    }

    /// Splits a name as the desktop app does: "Last, First" when there is a comma, otherwise the last word is the last name.
    private static func name(from string: String) -> [String: Any] {
        let name = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comma = name.firstIndex(of: ",") {
            let lastName = name[..<comma].trimmingCharacters(in: .whitespaces)
            let firstName = name[name.index(after: comma)...].trimmingCharacters(in: .whitespaces)
            return ["lastName": lastName, "firstName": firstName]
        }
        let words = name.split(whereSeparator: { $0.isWhitespace })
        guard words.count > 1, let last = words.last else { return ["name": name] }
        return ["lastName": String(last), "firstName": words.dropLast().joined(separator: " ")]
    }

    private static func isbnFromIdentifier(_ identifier: PackageParser.Identifier) -> String? {
        let value = identifier.value.lowercased()
        let isISBN = identifier.scheme?.lowercased() == "isbn" || value.hasPrefix("urn:isbn:") || value.hasPrefix("isbn")
        let candidates = ISBNParser.isbns(from: identifier.value.uppercased())
        // Identifiers without a scheme are often UUIDs or URLs, so only take a whole ISBN-13 from those.
        if isISBN {
            return candidates.first
        }
        let digits = identifier.value.filter({ $0.isNumber })
        return candidates.first(where: { $0.count == 13 && $0 == digits })
    }

    private static func dois(in string: String) -> [String] {
        let range = NSRange(string.startIndex..., in: string)
        return doiRegex.matches(in: string, range: range).compactMap { match in
            guard let range = Range(match.range, in: string) else { return nil }
            var doi = String(string[range])
            if doi.hasSuffix(")") && !doi.contains("(") {
                doi.removeLast()
            }
            if doi.hasSuffix("}") && !doi.contains("{") {
                doi.removeLast()
            }
            return doi
        }
    }

    private static func unique(_ strings: [String]) -> [String] {
        var seen: Set<String> = []
        return strings.filter({ seen.insert($0).inserted })
    }

    // MARK: - Archive

    private static func data(at path: String, in archive: Archive) -> Data? {
        guard let entry = archive[path], entry.type == .file, entry.uncompressedSize <= maxEntrySize else { return nil }
        var data = Data()
        do {
            // Declared size in ZIP header can't be trusted, enforce limit on actually extracted bytes.
            _ = try archive.extract(entry, skipCRC32: true, consumer: { chunk in
                guard UInt64(data.count) + UInt64(chunk.count) <= maxEntrySize else { throw CocoaError(.fileReadTooLarge) }
                data.append(chunk)
            })
            return data
        } catch let error {
            DDLogWarn("EPUBMetadataReader: can't extract epub entry; path=\(path); error=\(error)")
            return nil
        }
    }

    /// Resolves (possibly relative and percent-encoded) href to an archive path.
    private static func resolve(href: String, relativeTo directory: String) -> String? {
        let base = URL(fileURLWithPath: "/" + directory, isDirectory: true)
        guard let url = URL(string: href, relativeTo: base) ?? href.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap({ URL(string: $0, relativeTo: base) }),
              url.isFileURL
        else { return nil }
        let path = url.standardizedFileURL.path
        return path.hasPrefix("/") ? String(path.dropFirst()) : path
    }

    // MARK: - Parsers

    private final class ContainerParser: NSObject, XMLParserDelegate {
        private var packagePath: String?

        static func packagePath(from data: Data) -> String? {
            let delegate = ContainerParser()
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.delegate = delegate
            parser.parse()
            return delegate.packagePath
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            guard elementName == "rootfile", let path = attributeDict["full-path"], !path.isEmpty else { return }
            packagePath = path
            parser.abortParsing()
        }
    }

    private final class PackageParser: NSObject, XMLParserDelegate {
        struct Item {
            let id: String
            let href: String
        }

        struct Identifier {
            let value: String
            let scheme: String?
        }

        struct Creator {
            let name: String
            let fileAs: String?
            let role: String?
            let isContributor: Bool
        }

        struct Package {
            let titles: [String]
            let creators: [Creator]
            let dates: [String]
            let publishers: [String]
            let languages: [String]
            let rights: [String]
            let descriptions: [String]
            let subjects: [String]
            let identifiers: [Identifier]
            let items: [Item]
            let spine: [String]
            let copyrightPageHrefs: [String]
        }

        private static let dcNamespace = "http://purl.org/dc/elements/1.1/"

        private struct Element {
            let name: String
            let attributes: [String: String]
            var text: String
        }

        private var elements: [(name: String, attributes: [String: String], text: String)] = []
        /// EPUB 3 `<meta refines="#id" property="…">` values by element id and property.
        private var refinements: [String: [String: String]] = [:]
        private var items: [Item] = []
        private var spine: [String] = []
        private var copyrightPageHrefs: [String] = []
        private var current: Element?
        private var isInMetadata = false

        static func parse(data: Data) -> Package {
            let delegate = PackageParser()
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.delegate = delegate
            parser.parse()
            return delegate.package
        }

        private var package: Package {
            func values(_ name: String) -> [String] {
                return elements.filter({ $0.name == name }).map({ $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty })
            }

            let creators = elements.compactMap { element -> Creator? in
                guard element.name == "creator" || element.name == "contributor" else { return nil }
                let name = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                let refined = element.attributes["id"].flatMap({ refinements[$0] }) ?? [:]
                return Creator(
                    name: name,
                    fileAs: (element.attributes["file-as"] ?? refined["file-as"]).flatMap({ $0.isEmpty ? nil : $0 }),
                    role: element.attributes["role"] ?? refined["role"],
                    isContributor: element.name == "contributor"
                )
            }
            let identifiers = elements.compactMap { element -> Identifier? in
                guard element.name == "identifier" else { return nil }
                let refined = element.attributes["id"].flatMap({ refinements[$0] }) ?? [:]
                return Identifier(value: element.text.trimmingCharacters(in: .whitespacesAndNewlines), scheme: element.attributes["scheme"] ?? refined["identifier-type"])
            }
            // EPUB 3 marks the publication date with no event, EPUB 2 with `opf:event="publication"`. Prefer those over modification dates.
            let dates = elements.filter({ $0.name == "date" })
                .sorted(by: { ($0.attributes["event"] ?? "publication") == "publication" && ($1.attributes["event"] ?? "publication") != "publication" })
                .map({ $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
                .filter({ !$0.isEmpty })

            return Package(
                titles: values("title"),
                creators: creators,
                dates: dates,
                publishers: values("publisher"),
                languages: values("language"),
                rights: values("rights"),
                descriptions: values("description"),
                subjects: values("subject"),
                identifiers: identifiers,
                items: items,
                spine: spine,
                copyrightPageHrefs: copyrightPageHrefs
            )
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            // With namespaces processed, prefixed attributes such as `opf:role` keep their prefix, so drop it.
            var attributes: [String: String] = [:]
            for (key, value) in attributeDict {
                attributes[key.components(separatedBy: ":").last ?? key] = value
            }

            switch elementName {
            case "metadata":
                isInMetadata = true

            case "meta" where isInMetadata:
                if attributes["refines"] != nil, attributes["property"] != nil {
                    current = Element(name: "meta", attributes: attributes, text: "")
                }

            case "item":
                if let id = attributes["id"], let href = attributes["href"] {
                    items.append(Item(id: id, href: href))
                }

            case "itemref":
                if let idref = attributes["idref"], attributes["linear"] != "no" {
                    spine.append(idref)
                }

            case "reference":
                if attributes["type"]?.lowercased() == "copyright-page", let href = attributes["href"] {
                    copyrightPageHrefs.append(href)
                }

            default:
                if isInMetadata, namespaceURI == Self.dcNamespace {
                    current = Element(name: elementName, attributes: attributes, text: "")
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            current?.text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            current?.text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "metadata" {
                isInMetadata = false
                return
            }
            guard let element = current, element.name == elementName else { return }
            current = nil
            if element.name == "meta" {
                guard let refines = element.attributes["refines"], let property = element.attributes["property"] else { return }
                let id = refines.hasPrefix("#") ? String(refines.dropFirst()) : refines
                refinements[id, default: [:]][property] = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                elements.append((element.name, element.attributes, element.text))
            }
        }
    }

    /// Text and link targets of an (X)HTML document, read leniently, because the copyright pages of many EPUBs aren't well formed XML.
    private enum DocumentText {
        private static let ignoredBlocks = try! NSRegularExpression(pattern: #"<(script|style|head)\b[^>]*>.*?</\1\s*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
        private static let links = try! NSRegularExpression(pattern: #"\bhref\s*=\s*["']([^"']*)["']"#, options: .caseInsensitive)
        private static let tags = try! NSRegularExpression(pattern: #"<[^>]*>"#)
        private static let entities: [String: String] = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&nbsp;": " ", "&#160;": " "]

        static func extract(from data: Data) -> (text: String, links: [String]) {
            var html = String(decoding: data, as: UTF8.self)
            var range = NSRange(html.startIndex..., in: html)
            let links = links.matches(in: html, range: range).compactMap({ Range($0.range(at: 1), in: html).map({ String(html[$0]) }) })
            html = ignoredBlocks.stringByReplacingMatches(in: html, range: range, withTemplate: " ")
            range = NSRange(html.startIndex..., in: html)
            var text = tags.stringByReplacingMatches(in: html, range: range, withTemplate: " ")
            for (entity, character) in entities {
                text = text.replacingOccurrences(of: entity, with: character)
            }
            return (text, links)
        }
    }
}
