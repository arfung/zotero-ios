//
//  ZoteroURIConverter.swift
//  Zotero
//
//  Created by Michal Rentka on 04.09.2024.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

final class ZoteroURIConverter {
    func convert(uri: String) -> (String, LibraryIdentifier)? {
        guard let components = URLComponents(string: uri) else { return nil }
        let pathComponents = components.path.components(separatedBy: "/")
        guard pathComponents.count == 5 else { return nil }
        switch pathComponents[1] {
        case "users":
            return (pathComponents[4], .custom(.myLibrary))

        case "groups":
            guard let groupId = Int(pathComponents[2]) else { return nil }
            return (pathComponents[4], .group(groupId))

        default:
            return nil
        }
    }

    /// The URI desktop Zotero gives an item, e.g. in the citations of notes.
    func uri(for key: String, libraryId: LibraryIdentifier) -> String {
        switch libraryId {
        case .custom:
            return "http://zotero.org/users/\(Defaults.shared.userId)/items/\(key)"

        case .group(let groupId):
            return "http://zotero.org/groups/\(groupId)/items/\(key)"
        }
    }
}
