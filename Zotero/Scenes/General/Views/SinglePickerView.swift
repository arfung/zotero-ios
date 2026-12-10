//
//  SinglePickerView.swift
//  Zotero
//
//  Created by Michal Rentka on 23/10/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import SwiftUI

struct SinglePickerView: View {
    @EnvironmentObject private var viewModel: ViewModel<SinglePickerActionHandler>

    let requiresSaveButton: Bool
    let requiresCancelButton: Bool
    let saveAction: (String) -> Void
    let closeAction: ((() -> Void)?) -> Void

    var body: some View {
        List {
            ForEach(self.viewModel.state.objects) { object in
                Button {
                    self.viewModel.process(action: .select(object.id))
                    if !self.requiresSaveButton {
                        self.save()
                    }
                } label: {
                    SinglePickerRow(text: object.name, isSelected: self.viewModel.state.selectedRow == object.id)
                }
                .foregroundStyle(.primary)
            }
        }
        .toolbar {
            if self.requiresCancelButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel, action: self.close)
                }
            }
            if self.requiresSaveButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.save, action: self.save)
                }
            }
        }
    }

    private func save() {
        self.closeAction({
            self.saveAction(self.viewModel.state.selectedRow)
        })
    }

    private func close() {
        self.closeAction(nil)
    }
}

struct SinglePickerView_Previews: PreviewProvider {
    static var previews: some View {
        SinglePickerView(requiresSaveButton: true,
                         requiresCancelButton: true,
                         saveAction: { _ in }, closeAction: { _ in })
            .environmentObject(ViewModel(initialState: SinglePickerState(objects: [], selectedRow: ""),
                                         handler: SinglePickerActionHandler()))
    }
}
