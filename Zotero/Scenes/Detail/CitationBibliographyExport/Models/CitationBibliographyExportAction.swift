//
//  CitationBibliographyExportAction.swift
//  Zotero
//
//  Created by Michal Rentka on 29.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

enum CitationBibliographyExportAction {
    case render
    case setMode(CitationBibliographyExportState.OutputMode)
    case setStyle(Style)
    case setLocale(id: String, name: String)
    case copy
    case share(CitationBibliographyExportState.ShareFormat)
    case endSession
}
