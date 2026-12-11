//
//  ItemDetailError.swift
//  Zotero
//
//  Created by Michal Rentka on 18/02/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

enum ItemDetailError: Error, Equatable, Hashable {
    enum AttachmentAddError: Error, Equatable, Hashable {
        case couldNotMoveFromSource([String])
        case someFailedCreation([String])
        case allFailedCreation
    }

    enum SnapshotError: Error, Equatable, Hashable {
        /// The URL leads to a file, such as a PDF, rather than to a webpage.
        case notWebpage
        /// The site showed a bot check instead of the page.
        case botCheck
        /// The page has nothing to show without its own scripts.
        case blankPage
        case failed
    }

    case typeNotSupported(String)
    case cantStoreChanges
    case droppedFields([String])
    case cantCreateData
    case cantTrashItem
    case cantSaveNote
    case cantAddAttachments(AttachmentAddError)
    case cantSaveSnapshot(SnapshotError)
    case cantSaveTags
    case cantRemoveItem
    case cantRemoveParent
    case cantRemoveCollection
}
