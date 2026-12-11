//
//  CiteSearchState.swift
//  Zotero
//
//  Created by Michal Rentka on 04.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct CiteSearchState: ViewModelState {
    struct Changes: OptionSet {
        typealias RawValue = UInt8

        let rawValue: UInt8

        static let styles = Changes(rawValue: 1 << 0)
        static let loading = Changes(rawValue: 1 << 1)
        static let preview = Changes(rawValue: 1 << 2)
    }

    let installedIds: Set<String>

    var changes: Changes
    var styles: [RemoteStyle]
    var filtered: [RemoteStyle]?
    var loading: Bool
    var error: Error?
    /// Sample citations from the style repository, by style id. Empty when a preview couldn't be loaded.
    var previews: [String: String]
    /// Ids of styles whose previews are being loaded.
    var loadingPreviewIds: Set<String>
    /// Id of the style whose preview was loaded last.
    var updatedPreviewId: String?

    init(installedIds: Set<String>) {
        self.installedIds = installedIds
        self.changes = []
        self.styles = []
        self.loading = false
        self.previews = [:]
        self.loadingPreviewIds = []
    }

    mutating func cleanup() {
        self.error = nil
        self.changes = []
        self.updatedPreviewId = nil
    }
}
