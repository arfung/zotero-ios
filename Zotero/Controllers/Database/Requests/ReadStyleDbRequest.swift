//
//  ReadStyleDbRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 11.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

struct ReadStyleDbRequest: DbResponseRequest {
    typealias Response = RStyle

    let identifier: String

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> RStyle {
        // Like desktop's Zotero.Styles.get, prefer the style that replaced a renamed one, if it's installed.
        if let newIdentifier = RenamedStyles.newIdentifier(for: identifier),
           let style = database.object(ofType: RStyle.self, forPrimaryKey: newIdentifier) {
            return style
        }
        guard let style = database.object(ofType: RStyle.self, forPrimaryKey: self.identifier) else {
            throw DbError.objectNotFound
        }
        return style
    }
}

/// Old style IDs and the styles that replaced them (desktop's resource/schema/renamed-styles.json).
/// For example, the old default `chicago-note-bibliography` is now `chicago-shortened-notes-bibliography`.
enum RenamedStyles {
    private static let prefix = "http://www.zotero.org/styles/"

    private static let renamed: [String: String] = {
        guard let url = Bundle.main.url(forResource: "renamed-styles", withExtension: "json", subdirectory: "Bundled"),
              let data = try? Data(contentsOf: url),
              let map = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else { return [:] }
        return map
    }()

    static func newIdentifier(for identifier: String) -> String? {
        guard identifier.hasPrefix(prefix), let newName = renamed[String(identifier.dropFirst(prefix.count))] else { return nil }
        return prefix + newName
    }
}
