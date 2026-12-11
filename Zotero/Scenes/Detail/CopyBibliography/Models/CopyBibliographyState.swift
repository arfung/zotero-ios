//
//  CopyBibliographyState.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 27/12/23.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

struct CopyBibliographyState: ViewModelState {
    /// What gets copied: Quick Copy's citation (⇧⌘A) or bibliography (⇧⌘C).
    enum Kind {
        case citation
        case bibliography
        /// Selected text in quotation marks, followed by the citation of its item at the page it's on.
        case quotation(text: String, pageLabel: String?)
    }

    let kind: Kind
    let itemIds: [String]
    let libraryId: LibraryIdentifier
    let styleId: String
    let localeId: String
    let exportAsHtml: Bool

    var citationSession: CitationController.Session?
    var processingBibliography = false
    var copied = false
    var error: Error?

    init(kind: Kind, itemIds: [String], libraryId: LibraryIdentifier, styleId: String, localeId: String, exportAsHtml: Bool) {
        self.kind = kind
        self.itemIds = itemIds
        self.libraryId = libraryId
        self.styleId = styleId
        self.localeId = localeId
        self.exportAsHtml = exportAsHtml
    }
    mutating func cleanup() {
        error = nil
    }
}
