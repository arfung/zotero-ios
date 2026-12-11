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
    private let disposeBag = DisposeBag()

    init(dbStorage: DbStorage, exportController: ExportController? = nil) {
        self.dbStorage = dbStorage
        self.exportController = exportController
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
}
