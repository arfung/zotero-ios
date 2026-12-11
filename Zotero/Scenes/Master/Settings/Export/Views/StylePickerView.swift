//
//  StylePickerView.swift
//  Zotero
//
//  Created by Michal Rentka on 14.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import SwiftUI

struct StylePickerView: View {
    @EnvironmentObject var viewModel: ViewModel<StylePickerActionHandler>
    @Environment(\.presentationMode) var presentationMode: Binding<PresentationMode>

    let picked: (Style) -> Void
    /// Called when an export format is picked. The formats are listed only when the state has them.
    var pickedExportFormat: ((ExportFormat) -> Void)?

    var body: some View {
        Form {
            if self.viewModel.state.exportFormats.isEmpty {
                self.styleRows
            } else {
                Section(header: Text(L10n.Settings.Export.styles)) {
                    self.styleRows
                }

                Section(header: Text(L10n.Settings.Export.exportFormats), footer: Text(L10n.Settings.Export.exportFormatFooter)) {
                    ForEach(self.viewModel.state.exportFormats, id: \.id) { format in
                        Button {
                            self.pickedExportFormat?(format)
                            self.presentationMode.wrappedValue.dismiss()
                        } label: {
                            SinglePickerRow(text: format.label, isSelected: (self.viewModel.state.selectedExportFormatId == format.id))
                                .foregroundStyle(Color(self.textColor))
                        }
                    }
                }
            }
        }
        .onAppear {
            self.viewModel.process(action: .load)
        }
    }

    @ViewBuilder
    private var styleRows: some View {
        if let results = self.viewModel.state.results {
            ForEach(results) { style in
                Button {
                    guard let style = Style(rStyle: style) else { return }
                    self.picked(style)
                    self.presentationMode.wrappedValue.dismiss()
                } label: {
                    StylePickerRow(title: style.title, preview: self.viewModel.state.previews[style.identifier]?.text, isSelected: (self.viewModel.state.selected == style.identifier))
                        .foregroundStyle(Color(self.textColor))
                }
            }
        }
    }

    private var textColor: UIColor {
        return UIColor.label
    }
}

/// A style's name with a sample citation under it, as rendered so far.
private struct StylePickerRow: View {
    let title: String
    let preview: String?
    let isSelected: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                if let preview {
                    Text(preview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
            }
            if isSelected {
                Spacer()
                Image(systemName: "checkmark")
                    .foregroundStyle(Asset.Colors.zoteroBlue.swiftUiColor)
            }
        }
    }
}

struct StylePickerView_Previews: PreviewProvider {
    static var previews: some View {
        StylePickerView(picked: { _ in })
    }
}
