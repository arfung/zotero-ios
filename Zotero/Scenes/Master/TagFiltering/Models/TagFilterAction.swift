//
//  TagFilterAction.swift
//  Zotero
//
//  Created by Michal Rentka on 22.03.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

enum TagFilterAction {
    case load(itemFilters: [ItemsFilter], collectionId: CollectionIdentifier, libraryId: LibraryIdentifier)
    case select(String)
    case deselect(String)
    case search(String)
    case setDisplayAll(Bool)
    case setShowAutomatic(Bool)
    case deselectAll
    case deselectAllWithoutNotifying
    case loadAutomaticCount(LibraryIdentifier)
    case deleteAutomatic(LibraryIdentifier)
    case assignTag(name: String, toItemKeys: Set<String>, libraryId: LibraryIdentifier)
    case renameTag(oldName: String, newName: String, libraryId: LibraryIdentifier)
    case deleteTag(name: String, libraryId: LibraryIdentifier)
    case splitTag(name: String, newNames: [String], libraryId: LibraryIdentifier)
    case setTagColor(name: String, color: String?, position: Int?, libraryId: LibraryIdentifier)
}
