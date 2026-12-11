//
//  RemoteStylesResponse.swift
//  Zotero
//
//  Created by Michal Rentka on 20.05.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift

struct RemoteStylesResponse: Decodable {
    let styles: [RemoteStyle]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()

        var styles: [RemoteStyle] = []

        while !container.isAtEnd {
            do {
                let style = try container.decode(RemoteStyle.self)
                styles.append(style)
            } catch let error {
                DDLogWarn("CitationStylesResponse: can't parse style - \(error)")
                _ = try container.decode(EmptyDecodable.self)
            }
        }

        self.styles = styles
    }
}

/// A style's sample citations and bibliography, as HTML, from zotero.org's style repository.
struct RemoteStylePreviewResponse: Decodable {
    let citation: [String]
    let bibliography: String?

    /// The repository's samples include a journal article by Hisakata et al.; its citation and bibliography entry make the preview,
    /// matching the sample that installed styles are previewed with.
    var text: String {
        let sampleAuthor = "Hisakata"
        let entries = (bibliography ?? "")
            .components(separatedBy: "<div class=\"csl-entry\"")
            .dropFirst()
            .map({ Self.plainText(fromHtml: "<div" + $0) })
            .filter({ !$0.isEmpty })
        let entry = entries.first(where: { $0.contains(sampleAuthor) }) ?? entries.first
        let citations = citation.map({ Self.plainText(fromHtml: $0) })
        let sampleCitation = citations.count > 1 ? citations[1] : citations.first
        return [sampleCitation, entry].compactMap({ $0 }).filter({ !$0.isEmpty }).joined(separator: "\n")
    }

    private static func plainText(fromHtml html: String) -> String {
        var text = html.replacingOccurrences(of: "</div><div", with: "</div> <div")
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = decodeEntities(in: text)
        return text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(in text: String) -> String {
        let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00a0}"]
        guard let regex = try? NSRegularExpression(pattern: "&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);") else { return text }
        var result = ""
        var location = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let nameRange = Range(match.range(at: 1), in: text) else { continue }
            result += text[location..<range.lowerBound]
            let name = String(text[nameRange])
            var scalar: Unicode.Scalar?
            if name.hasPrefix("#x") {
                scalar = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init)
            } else if name.hasPrefix("#") {
                scalar = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init)
            }
            if let scalar {
                result.append(Character(scalar))
            } else {
                result += named[name] ?? String(text[range])
            }
            location = range.upperBound
        }
        result += text[location...]
        return result
    }
}
