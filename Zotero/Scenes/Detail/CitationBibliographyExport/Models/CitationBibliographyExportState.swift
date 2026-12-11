//
//  CitationBibliographyExportState.swift
//  Zotero
//
//  Created by Michal Rentka on 29.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct CitationBibliographyExportState: ViewModelState {
    struct Changes: OptionSet {
        typealias RawValue = UInt8

        let rawValue: UInt8

        /// Style, language or mode changed.
        static let options = Changes(rawValue: 1 << 0)
        /// The preview was rendered again, or rendering started or failed.
        static let preview = Changes(rawValue: 1 << 1)
        static let copied = Changes(rawValue: 1 << 2)
        static let output = Changes(rawValue: 1 << 3)
    }

    enum Error: Swift.Error {
        case cantCreateData
    }

    enum OutputMode: Int, Codable {
        case citation
        case bibliography
    }

    /// Formats shared as they come from the citation engine. PDF is made from the preview, by the view.
    enum ShareFormat {
        case rtf
        case html
        case text
    }

    enum Output {
        case file(URL)
        case text(String)
    }

    /// Style and language a citation session was started with.
    struct SessionKey: Equatable {
        let styleId: String
        let localeId: String
    }

    let itemIds: [String]
    let libraryId: LibraryIdentifier
    /// Names the shared files, e.g. the collection the bibliography was made from.
    let title: String?

    var style: Style
    /// Recently used styles, the current one included, most recent first.
    var recentStyles: [Style]
    var localeId: String
    var localeName: String
    var languagePickerEnabled: Bool
    var mode: OutputMode

    /// The rendered citations or bibliography, as an HTML fragment.
    var preview: String?
    var isLoading: Bool
    var error: Swift.Error?
    var output: Output?
    var changes: Changes

    var citationSession: CitationController.Session?
    var sessionKey: SessionKey?
    /// Counts renders, so that a result which arrives after the options changed again is dropped.
    var renderId: Int

    var fileName: String {
        if let title, !title.isEmpty {
            return title
        }
        switch mode {
        case .bibliography:
            return L10n.Citation.bibliography

        case .citation:
            return style.isNoteStyle ? L10n.Citation.notes : L10n.Citation.citations
        }
    }

    init(
        itemIds: [String],
        libraryId: LibraryIdentifier,
        title: String?,
        selectedStyle: Style,
        recentStyles: [Style],
        selectedLocaleId: String,
        languagePickerEnabled: Bool,
        selectedMode: OutputMode
    ) {
        self.itemIds = itemIds
        self.libraryId = libraryId
        self.title = title
        style = selectedStyle
        self.recentStyles = recentStyles
        localeId = selectedLocaleId
        localeName = Locale.current.localizedString(forIdentifier: selectedLocaleId) ?? selectedLocaleId
        self.languagePickerEnabled = languagePickerEnabled
        mode = selectedMode
        isLoading = false
        changes = []
        renderId = 0
    }

    mutating func cleanup() {
        changes = []
        output = nil
    }
}
