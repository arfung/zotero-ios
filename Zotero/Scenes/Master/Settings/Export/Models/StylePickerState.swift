//
//  StylePickerState.swift
//  Zotero
//
//  Created by Michal Rentka on 14.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

struct StylePickerState: ViewModelState {
    let selected: String
    var results: Results<RStyle>?
    /// Export formats offered after the styles, as in desktop's Quick Copy Item Format. Empty when the picker lists only styles.
    var exportFormats: [ExportFormat] = []
    let selectedExportFormatId: String?
    /// Sample citations, by style id, shown under the style names as they're rendered.
    var previews: [String: CitationController.StylePreview] = [:]

    init(selected: String, selectedExportFormatId: String? = nil) {
        self.selected = selected
        self.selectedExportFormatId = selectedExportFormatId
    }

    func cleanup() {}
}
