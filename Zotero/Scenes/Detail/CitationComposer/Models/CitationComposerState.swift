//
//  CitationComposerState.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

struct CitationComposerState: ViewModelState {
    /// What the composer's primary action does.
    enum Mode {
        /// Copies the citation, like desktop's citation dialog used outside a document.
        case copy
        /// Gives the citation to the note editor, which inserts it or replaces the citation being edited.
        case insert
    }

    enum Tab {
        case citation
        /// Quotations of the open document's annotations, each with its citation (desktop's Annotations mode).
        case annotations
    }

    /// A source of the citation as the list shows it.
    struct Source: Hashable {
        var item: CitationController.CitedItem
        let title: String
        let subtitle: String
        /// Whether the prefix, suffix and Omit Author rows are shown.
        var showsMoreOptions: Bool

        var key: String { item.key }
    }

    struct SearchResult: Hashable {
        let key: String
        let title: String
        let subtitle: String
    }

    struct Annotation: Hashable {
        let key: String
        let text: String
        let comment: String
        let pageLabel: String
        let color: String
    }

    /// The annotations of the document a reader opened the composer from.
    struct AnnotationsSource {
        let attachmentKey: String
        /// The item the document belongs to, which the quotations cite.
        let parentKey: String
    }

    /// The citation the note editor gets: each source with its CSL JSON, which the note stores.
    struct Insertion {
        let items: [CitationController.CitedItem]
        let cslItems: [String: [String: Any]]
    }

    struct Changes: OptionSet {
        typealias RawValue = UInt16

        let rawValue: UInt16

        static let sources = Changes(rawValue: 1 << 0)
        static let preview = Changes(rawValue: 1 << 1)
        static let height = Changes(rawValue: 1 << 2)
        static let copied = Changes(rawValue: 1 << 3)
        static let inserted = Changes(rawValue: 1 << 4)
        static let searchResults = Changes(rawValue: 1 << 5)
        static let tab = Changes(rawValue: 1 << 6)
        static let annotations = Changes(rawValue: 1 << 7)
        static let working = Changes(rawValue: 1 << 8)
        static let webViewLoaded = Changes(rawValue: 1 << 9)
    }

    enum Error: Swift.Error {
        case cantPreloadWebView
        case styleMissing
    }

    let libraryId: LibraryIdentifier
    let styleId: String
    let localeId: String
    let exportAsHtml: Bool
    let mode: Mode
    /// Items offered before anything is typed in the search field, e.g. the items selected in the list.
    let suggestedKeys: [String]
    let annotationsSource: AnnotationsSource?

    var tab: Tab
    var sources: [Source]
    var keepSorted: Bool
    var session: CitationController.Session?
    var preview: String?
    var previewHeight: CGFloat
    var searchText: String
    var searchResults: [SearchResult]
    var annotations: [Annotation]
    var selectedAnnotationKeys: Set<String>
    var isWorking: Bool
    var insertion: Insertion?
    var error: Error?
    var changes: Changes

    init(
        sources: [CitationController.CitedItem],
        libraryId: LibraryIdentifier,
        styleId: String,
        localeId: String,
        exportAsHtml: Bool,
        mode: Mode,
        suggestedKeys: [String],
        annotationsSource: AnnotationsSource?
    ) {
        self.libraryId = libraryId
        self.styleId = styleId
        self.localeId = localeId
        self.exportAsHtml = exportAsHtml
        self.mode = mode
        self.suggestedKeys = suggestedKeys
        self.annotationsSource = annotationsSource
        // Titles are filled in when the composer loads.
        self.sources = sources.map({ Source(item: $0, title: "", subtitle: "", showsMoreOptions: !$0.prefix.isEmpty || !$0.suffix.isEmpty || $0.omitAuthor) })
        tab = .citation
        keepSorted = true
        previewHeight = 20
        searchText = ""
        searchResults = []
        annotations = []
        selectedAnnotationKeys = []
        isWorking = false
        changes = []
    }

    mutating func cleanup() {
        error = nil
        changes = []
    }
}
