//
//  TagPickerActionHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 09/09/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Combine
import Foundation

import CocoaLumberjackSwift
import OrderedCollections
import RealmSwift

struct TagPickerActionHandler: ViewModelActionHandler {
    typealias Action = TagPickerAction
    typealias State = TagPickerState

    private unowned let dbStorage: DbStorage

    init(dbStorage: DbStorage) {
        self.dbStorage = dbStorage
    }

    func process(action: TagPickerAction, in viewModel: ViewModel<TagPickerActionHandler>) {
        switch action {
        case .select(let name):
            self.update(viewModel: viewModel) { state in
                state.selectedTags.insert(name)
                state.changes = .selection
            }

        case .deselect(let name):
            self.update(viewModel: viewModel) { state in
                state.selectedTags.remove(name)
                state.changes = .selection
            }

        case .load:
            self.load(in: viewModel)

        case .search(let term):
            self.search(with: term, in: viewModel)

        case .add(let name):
            self.add(name: name, in: viewModel)

        case .addMany(let names):
            self.add(names: names, in: viewModel)
        }
    }

    /// Adds and selects several tags, e.g. lines of pasted text, whether or not tags are being searched.
    private func add(names: [String], in viewModel: ViewModel<TagPickerActionHandler>) {
        let names = names.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty })
        guard !names.isEmpty else { return }
        self.update(viewModel: viewModel) { state in
            if let snapshot = state.snapshot {
                state.tags = snapshot
                state.snapshot = nil
            }
            for name in names {
                if !state.tags.contains(where: { $0.name == name }) {
                    let tag = Tag(name: name, color: "")
                    let index = Array(state.tags).index(of: tag, sortedBy: { $0.name.caseInsensitiveCompare($1.name) == .orderedAscending })
                    state.tags.insert(tag, at: index)
                }
                state.selectedTags.insert(name)
            }
            state.searchTerm = ""
            state.addedTagName = names.last
            state.showAddTagButton = false
            state.changes = [.tags, .selection]
        }
    }

    private func add(name: String, in viewModel: ViewModel<TagPickerActionHandler>) {
        guard let snapshot = viewModel.state.snapshot else { return }
        self.update(viewModel: viewModel) { state in
            state.tags = snapshot
            let tag: Tag

            if let existing = snapshot.first(where: { $0.name == name }) {
                tag = existing
            } else {
                tag = Tag(name: name, color: "")

                let index = Array(state.tags).index(of: tag, sortedBy: { $0.name.caseInsensitiveCompare($1.name) == .orderedAscending })
                state.tags.insert(tag, at: index)
            }

            state.selectedTags.insert(tag.name)

            state.snapshot = nil
            state.searchTerm = ""
            state.addedTagName = tag.name
            state.showAddTagButton = false
            state.changes = [.tags, .selection]
        }
    }

    private func search(with term: String, in viewModel: ViewModel<TagPickerActionHandler>) {
        if !term.isEmpty {
            self.update(viewModel: viewModel) { state in
                if state.snapshot == nil {
                    state.snapshot = state.tags
                }
                state.searchTerm = term
                state.tags = (state.snapshot ?? state.tags).filter({ $0.name.localizedCaseInsensitiveContains(term) })
                state.changes = .tags
                state.showAddTagButton = state.tags.isEmpty || !state.tags.contains(where: { $0.name == term })
            }
        } else {
            guard let snapshot = viewModel.state.snapshot else { return }
            self.update(viewModel: viewModel) { state in
                state.tags = snapshot
                state.snapshot = nil
                state.searchTerm = ""
                state.changes = .tags
                state.showAddTagButton = false
            }
        }
    }

    private func load(in viewModel: ViewModel<TagPickerActionHandler>) {
        do {
            let request = ReadTagPickerTagsDbRequest(libraryId: viewModel.state.libraryId)
            let results = try self.dbStorage.perform(request: request, on: .main)
            let colored = results.filter("color != \"\"").sorted(byKeyPath: "order")
            let emoji = results.filter("emojiGroup != nil and color = \"\"").sorted(byKeyPath: "name")
            let others = results.filter("color = \"\" && emojiGroup = nil").sorted(byKeyPath: "name")
            let tags = Array(colored.map(Tag.init)) + Array(emoji.map(Tag.init)) + Array(others.map(Tag.init))
            self.update(viewModel: viewModel) { state in
                state.tags = OrderedSet(tags)
                let selected = state.selectedTags
                state.initiallySelected = tags.filter({ selected.contains($0.name) })
                state.changes = [.tags, .selection]
            }
        } catch let error {
            DDLogError("TagPickerActionHandler: can't load tag: \(error)")
            self.update(viewModel: viewModel) { state in
                state.error = .loadingFailed
            }
        }
    }
}
