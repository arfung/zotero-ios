//
//  ExportActionHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 11.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RxSwift

struct ExportActionHandler: ViewModelActionHandler {
    typealias Action = ExportAction
    typealias State = ExportState

    func process(action: ExportAction, in viewModel: ViewModel<ExportActionHandler>) {
        switch action {
        case .setCopyAsHtml(let value):
            self.update(viewModel: viewModel) { state in
                state.copyAsHtml = value
            }
            Defaults.shared.quickCopyAsHtml = value

        case .updateLocale(let locale):
            Defaults.shared.quickCopyLocaleId = locale.id
            self.update(viewModel: viewModel) { state in
                state.selectedLanguage = locale.name
            }

        case .updateStyle(let style):
            guard style.identifier != Defaults.shared.quickCopyStyleId || viewModel.state.exportFormatLabel != nil else { return }

            Defaults.shared.quickCopyExportTranslatorId = ""
            Defaults.shared.quickCopyExportTranslatorLabel = ""
            // The Cite menu's "Copy Bibliography" depends on the format
            UIMenuSystem.main.setNeedsRebuild()

            self.update(viewModel: viewModel) { state in
                state.exportFormatLabel = nil
                state.selectedStyle = style.title
                Defaults.shared.quickCopyStyleId = style.identifier

                if let localeId = style.defaultLocale {
                    state.selectedLanguage = Locale.current.localizedString(forIdentifier: localeId) ?? localeId
                    state.languagePickerEnabled = false
                } else {
                    state.languagePickerEnabled = true
                    state.selectedLanguage = Locale.current.localizedString(forIdentifier: Defaults.shared.quickCopyLocaleId) ?? Defaults.shared.quickCopyLocaleId
                }
            }

        case .updateExportFormat(let format):
            Defaults.shared.quickCopyExportTranslatorId = format.id
            Defaults.shared.quickCopyExportTranslatorLabel = format.label
            UIMenuSystem.main.setNeedsRebuild()
            self.update(viewModel: viewModel) { state in
                state.exportFormatLabel = format.label
            }

        case .setNoteFormat(let format):
            Defaults.shared.noteQuickCopyFormat = format.rawValue
            self.update(viewModel: viewModel) { state in
                state.noteFormat = format
            }
        }
    }
}
