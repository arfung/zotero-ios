//
//  StylePickerActionHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 14.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import RxSwift

final class StylePickerActionHandler: ViewModelActionHandler {
    typealias Action = StylePickerAction
    typealias State = StylePickerState

    private unowned let dbStorage: DbStorage
    /// Lists the Quick Copy export formats too, when given.
    private weak var exportController: ExportController?
    /// Renders a sample citation under each style, when given.
    private weak var citationController: CitationController?
    private let preview: Preview?
    private let disposeBag = DisposeBag()

    /// What style previews are rendered from: an item, or the built-in sample without one, in a locale.
    struct Preview {
        let itemKey: String?
        let libraryId: LibraryIdentifier?
        let localeId: String
    }

    init(dbStorage: DbStorage, exportController: ExportController? = nil, citationController: CitationController? = nil, preview: Preview? = nil) {
        self.dbStorage = dbStorage
        self.exportController = exportController
        self.citationController = citationController
        self.preview = preview
    }

    func process(action: StylePickerAction, in viewModel: ViewModel<StylePickerActionHandler>) {
        switch action {
        case .load:
            self.load(in: viewModel)
        }
    }

    private func load(in viewModel: ViewModel<StylePickerActionHandler>) {
        do {
            let styles = try self.dbStorage.perform(request: ReadInstalledStylesDbRequest(), on: .main)
            self.update(viewModel: viewModel) { state in
                state.results = styles
            }
            loadPreviews(for: Array(styles.map({ $0.identifier })), in: viewModel)
        } catch let error {
            DDLogError("StylePickerActionHandler: can't read styles - \(error)")
        }

        exportController?.formats()
            .subscribe(onSuccess: { [weak self, weak viewModel] formats in
                guard let self, let viewModel else { return }
                update(viewModel: viewModel) { state in
                    state.exportFormats = formats.filter({ $0.isQuickCopyFormat })
                }
            }, onFailure: { error in
                DDLogError("StylePickerActionHandler: can't load export formats - \(error)")
            })
            .disposed(by: disposeBag)
    }

    private func loadPreviews(for styleIds: [String], in viewModel: ViewModel<StylePickerActionHandler>) {
        guard let citationController, let preview else { return }
        citationController.stylePreviews(for: styleIds, itemKey: preview.itemKey, libraryId: preview.libraryId, localeId: preview.localeId)
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self, weak viewModel] styleId, stylePreview in
                guard let self, let viewModel else { return }
                update(viewModel: viewModel) { state in
                    state.previews[styleId] = stylePreview
                }
            }, onError: { error in
                DDLogError("StylePickerActionHandler: can't render previews - \(error)")
            })
            .disposed(by: disposeBag)
    }
}
