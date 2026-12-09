//
//  ItemsFilter.swift
//  Zotero
//
//  Created by Michal Rentka on 13.04.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

enum ItemsFilter: Equatable {
    case downloadedFiles
    case tags(Set<String>)
    case advancedSearch(AdvancedSearch)

    var tags: Set<String>? {
        switch self {
        case .tags(let tags):
            return tags

        case .downloadedFiles, .advancedSearch:
            return nil
        }
    }

    var isDownloadedFilesFilter: Bool {
        switch self {
        case .tags, .advancedSearch:
            return false

        case .downloadedFiles:
            return true
        }
    }

    var advancedSearch: AdvancedSearch? {
        switch self {
        case .advancedSearch(let search):
            return search

        case .downloadedFiles, .tags:
            return nil
        }
    }

    var isAdvancedSearch: Bool {
        return advancedSearch != nil
    }

    static func == (lhs: ItemsFilter, rhs: ItemsFilter) -> Bool {
        switch (lhs, rhs) {
        case (.downloadedFiles, .downloadedFiles):
            return true

        case (.tags(let lTags), .tags(let rTags)):
            return lTags == rTags

        case (.advancedSearch(let lSearch), .advancedSearch(let rSearch)):
            return lSearch == rSearch

        default:
            return false
        }
    }
}
