//
//  CollectionEditView.swift
//  Zotero
//
//  Created by Michal Rentka on 24/09/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import SwiftUI

struct CollectionEditView: View {
    @EnvironmentObject var viewModel: ViewModel<CollectionEditActionHandler>

    weak var coordinatorDelegate: CollectionEditingCoordinatorDelegate?

    private var title: Text {
        return Text(self.viewModel.state.key == nil ? L10n.Collections.createTitle : L10n.Collections.editTitle)
    }

    var body: some View {
        Form {
            Section {
                TextField(L10n.name, text: self.viewModel.binding(keyPath: \.name, action: { .setName($0) }))
            }

            Section {
                Button {
                    self.showPickerView()
                } label: {
                    HStack {
                        Image(uiImage: self.viewModel.state.parent == nil ?
                                        .libraryIcon() :
                                        (Collection.folderIcon ?? Asset.Images.Cells.collection.image))
                            .renderingMode(.template)
                            .foregroundStyle(Asset.Colors.zoteroBlue.swiftUiColor)
                        Text(self.viewModel.state.parent?.name ?? self.viewModel.state.library.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.gray)
                    }
                }
            }

            if self.viewModel.state.key != nil {
                Section {
                    Button {
                        self.viewModel.process(action: .delete)
                    } label: {
                        Text(L10n.Collections.delete)
                            .foregroundStyle(Color.red)
                    }
                    Button {
                        self.viewModel.process(action: .deleteWithItems)
                    } label: {
                        Text(L10n.Collections.deleteWithItems)
                            .foregroundStyle(Color.red)
                    }
                }
            }

            if self.viewModel.state.shouldDismiss {
                Text("").onAppear {
                    self.coordinatorDelegate?.dismiss()
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                leadingItems
            }
            ToolbarItem(placement: .confirmationAction) {
                trailingItems
            }
        }
        .navigationTitle(self.title)
        .navigationBarTitleDisplayMode(.inline)
        .alert(item: self.viewModel.binding(keyPath: \.error, action: { .setError($0) })) { error -> Alert in
            return Alert(title: Text(L10n.error), message: Text(error.localizedDescription))
        }
        .disabled(self.viewModel.state.loading)
    }

    private var leadingItems: some View {
        Button(action: {
            self.coordinatorDelegate?.dismiss()
        }, label: {
            Text(L10n.cancel)
        })
    }

    private var trailingItems: some View {
        Group {
            if self.viewModel.state.loading {
                ActivityIndicatorView(style: .medium, isAnimating: .constant(true))
            } else {
                Button {
                    self.viewModel.process(action: .save)
                } label: {
                    Text(L10n.save)
                }
            }
        }
    }

    private func showPickerView() {
        self.coordinatorDelegate?.showCollectionPicker(viewModel: self.viewModel)
    }
}

struct CollectionEditView_Previews: PreviewProvider {
    static var previews: some View {
        let state = CollectionEditState(library: .init(identifier: .custom(.myLibrary),
                                                       name: "My Librrary",
                                                       metadataEditable: true,
                                                       filesEditable: true),
                                        key: nil,
                                        name: "",
                                        parent: nil)
        let handler = CollectionEditActionHandler(dbStorage: Controllers().userControllers!.dbStorage)
        return CollectionEditView().environmentObject(ViewModel(initialState: state, handler: handler))
    }
}
