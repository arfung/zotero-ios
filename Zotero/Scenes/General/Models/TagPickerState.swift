//
//  TagPickerState.swift
//  Zotero
//
//  Created by Michal Rentka on 28/02/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import OrderedCollections

struct TagPickerState: ViewModelState {
    enum Error: Swift.Error {
        case loadingFailed
    }

    struct Changes: OptionSet {
        typealias RawValue = UInt8

        let rawValue: UInt8

        static let tags = Changes(rawValue: 1 << 0)
        static let selection = Changes(rawValue: 1 << 1)
    }

    let libraryId: LibraryIdentifier

    var tags: OrderedSet<Tag>
    var snapshot: OrderedSet<Tag>?
    /// Tags selected when the picker opened, shown above all tags and kept there when deselected (upstream issue #216).
    var initiallySelected: [Tag]
    var selectedTags: Set<String>
    var searchTerm: String
    var showAddTagButton: Bool
    var addedTagName: String?
    var error: Error?
    var changes: Changes

    init(libraryId: LibraryIdentifier, selectedTags: Set<String>, tags: [Tag] = []) {
        self.libraryId = libraryId
        self.tags = OrderedSet(tags)
        self.initiallySelected = tags.filter({ selectedTags.contains($0.name) })
        self.searchTerm = ""
        self.selectedTags = selectedTags
        self.showAddTagButton = false
        self.changes = []
    }

    mutating func cleanup() {
        self.changes = []
        self.error = nil
        self.addedTagName = nil
    }
}
