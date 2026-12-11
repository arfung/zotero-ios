//
//  TagPickerViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 19/10/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

final class TagPickerViewController: UIViewController {
    private enum Section: Hashable {
        case current
        case tags
        case add
    }

    private enum Row: Hashable {
        /// A tag in the section of tags selected when the picker opened. The tag is also listed with all tags.
        case current(Tag)
        case tag(Tag)
        case add(String)

        var tag: Tag? {
            switch self {
            case .current(let tag), .tag(let tag):
                return tag

            case .add:
                return nil
            }
        }
    }

    private weak var tableView: UITableView!

    private static let addCellId = "AddCell"
    private static let tagCellId = "TagCell"
    private var dataSource: TableViewDiffableDataSource<Section, Row>!

    private let viewModel: ViewModel<TagPickerActionHandler>
    private let saveAction: ([Tag]) -> Void
    private let disposeBag: DisposeBag

    // MARK: - Lifecycle

    init(viewModel: ViewModel<TagPickerActionHandler>, saveAction: @escaping ([Tag]) -> Void) {
        self.viewModel = viewModel
        self.saveAction = saveAction
        disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .systemBackground

        setupTableView()
        setupSearchBar()
        setupNavigationBar()

        viewModel.stateObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                self?.update(to: state)
            })
            .disposed(by: disposeBag)

        if viewModel.state.tags.isEmpty {
            viewModel.process(action: .load)
        } else {
            updateTags(to: viewModel.state)
        }

        func setupTableView() {
            let tableView = UITableView(frame: .zero, style: .plain)
            tableView.backgroundColor = .systemBackground
            tableView.rowHeight = UITableView.automaticDimension
            tableView.estimatedRowHeight = UITableView.automaticDimension
            tableView.sectionHeaderHeight = 28
            tableView.sectionFooterHeight = 28
            tableView.delegate = self
            dataSource = TableViewDiffableDataSource<Section, Row>(tableView: tableView) { tableView, indexPath, row in
                switch row {
                case .tag(let tag), .current(let tag):
                    let cell = tableView.dequeueReusableCell(withIdentifier: Self.tagCellId, for: indexPath)
                    if let cell = cell as? TagPickerCell {
                        cell.setup(with: tag)
                    }
                    return cell

                case .add(let searchTerm):
                    let cell = tableView.dequeueReusableCell(withIdentifier: Self.addCellId, for: indexPath)
                    cell.textLabel?.text = L10n.TagPicker.createTag(searchTerm)
                    return cell
                }
            }
            dataSource.canEditRow = { [weak self] indexPath in
                return self?.dataSource.itemIdentifier(for: indexPath)?.tag != nil
            }
            dataSource.titleForHeader = { [weak self] section in
                guard let self, dataSource.snapshot().sectionIdentifiers.contains(.current) else { return nil }
                switch dataSource.snapshot().sectionIdentifiers[section] {
                case .current:
                    return L10n.Tags.Picker.current

                case .tags:
                    return L10n.Tags.Picker.all

                case .add:
                    return nil
                }
            }
            tableView.allowsMultipleSelectionDuringEditing = true
            tableView.isEditing = true
            tableView.register(UINib(nibName: "TagPickerCell", bundle: nil), forCellReuseIdentifier: Self.tagCellId)
            tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.addCellId)
            tableView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(tableView)
            self.tableView = tableView

            NSLayoutConstraint.activate([
                tableView.topAnchor.constraint(equalTo: view.topAnchor),
                tableView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                tableView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
                tableView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
            ])
        }

        func setupSearchBar() {
            let searchController = UISearchController()
            searchController.obscuresBackgroundDuringPresentation = false
            searchController.hidesNavigationBarDuringPresentation = false
            searchController.searchBar.placeholder = L10n.TagPicker.placeholder
            searchController.searchBar.autocapitalizationType = .none

            searchController.searchBar.rx.text.observe(on: MainScheduler.instance)
                .debounce(.milliseconds(150), scheduler: MainScheduler.instance)
                .subscribe(onNext: { [weak self] text in
                    self?.viewModel.process(action: .search(text ?? ""))
                })
                .disposed(by: disposeBag)

            searchController.searchBar.rx.setDelegate(self).disposed(by: disposeBag)

            searchController.searchBar.rx.searchButtonClicked.observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] in
                    self?.addTagIfNeeded()
                })
                .disposed(by: disposeBag)

            navigationItem.searchController = searchController
            navigationItem.preferredSearchBarPlacement = .stacked
            navigationItem.hidesSearchBarWhenScrolling = false
        }

        func setupNavigationBar() {
            let left = UIBarButtonItem(title: L10n.cancel)
            left.rx.tap
                .subscribe(onNext: { [weak self] in
                    self?.dismiss()
                })
                .disposed(by: disposeBag)
            navigationItem.leftBarButtonItem = left

            let right = UIBarButtonItem(title: L10n.save, style: .done, target: nil, action: nil)
            right.rx.tap
                 .subscribe(onNext: { [weak self] in
                     guard let self else { return }
                     save()
                     dismiss()
                 })
                 .disposed(by: disposeBag)
            navigationItem.rightBarButtonItem = right
        }
    }

    // MARK: - Actions

    private func update(to state: TagPickerState) {
        if state.changes.contains(.selection) {
            title = L10n.TagPicker.title(state.selectedTags.count)
        }

        if state.changes.contains(.tags) {
            updateTags(to: state)
        }

        if let error = state.error {
            // TODO: - show error
        }
    }

    private func updateTags(to state: TagPickerState) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Row>()
        if state.searchTerm.isEmpty && !state.initiallySelected.isEmpty {
            snapshot.appendSections([.current])
            snapshot.appendItems(state.initiallySelected.map({ .current($0) }), toSection: .current)
        }
        snapshot.appendSections([.tags, .add])
        snapshot.appendItems(state.tags.map({ .tag($0) }), toSection: .tags)
        if state.showAddTagButton {
            snapshot.appendItems([.add(state.searchTerm)], toSection: .add)
        }

        dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
            self?.selectTags(in: state)
        }
    }

    private func selectTags(in state: TagPickerState) {
        for name in state.selectedTags {
            guard let tag = state.tags.first(where: { $0.name == name }) else { continue }
            if let indexPath = dataSource.indexPath(for: .tag(tag)) {
                tableView.selectRow(at: indexPath, animated: false, scrollPosition: (state.addedTagName == name ? .middle : .none))
            }
            if let indexPath = dataSource.indexPath(for: .current(tag)) {
                tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
            }
        }
    }

    /// Selects or deselects the other row of a tag listed twice, in the current tags and with all tags.
    private func setTwin(of row: Row, selected: Bool) {
        let twin: Row
        switch row {
        case .current(let tag):
            twin = .tag(tag)

        case .tag(let tag):
            twin = .current(tag)

        case .add:
            return
        }
        guard let indexPath = dataSource.indexPath(for: twin) else { return }
        if selected {
            tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
        } else {
            tableView.deselectRow(at: indexPath, animated: false)
        }
    }

    private func addTagIfNeeded() {
        guard let searchController = navigationItem.searchController, !viewModel.state.searchTerm.isEmpty, let text = searchController.searchBar.text, !text.isEmpty else { return }
        // Desktop's long tag fixer, before the tag is created rather than when it fails to sync
        if text.trimmingCharacters(in: .whitespacesAndNewlines).count > TagSplitterView.maxLength {
            showSplitter(for: text, allowsKeepingWhole: false)
            return
        }
        viewModel.process(action: .add(text))
        searchController.searchBar.text = nil
        searchController.isActive = false
    }

    private func showSplitter(for text: String, allowsKeepingWhole: Bool) {
        let delimiter = TagSplitterView.pasteDelimiter(in: text) ?? ";"
        let view = TagSplitterView(tag: text, delimiter: delimiter, context: .newTag(allowsKeepingWhole: allowsKeepingWhole)) { [weak self] result in
            guard let self else { return }
            dismiss(animated: true)
            guard case .tags(let names) = result else { return }
            addTags(names)
        }
        presentTagEditingSheet(view)
    }

    private func addTags(_ names: [String]) {
        viewModel.process(action: .addMany(names))
        if let searchController = navigationItem.searchController {
            searchController.searchBar.text = nil
            searchController.isActive = false
        }
    }

    private func save() {
        let allTags = viewModel.state.snapshot ?? viewModel.state.tags
        let tags = viewModel.state.selectedTags.compactMap { id in
            allTags.first(where: { $0.id == id })
        }.sorted(by: { $0.name < $1.name })
        saveAction(tags)
    }

    private func dismiss() {
        guard let navigationController else {
            presentingViewController?.dismiss(animated: true, completion: nil)
            return
        }

        if navigationController.viewControllers.count == 1 {
            navigationController.dismiss(animated: true, completion: nil)
        } else {
            navigationController.popViewController(animated: true)
        }
    }
}

extension TagPickerViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return }

        switch row {
        case .add:
            addTagIfNeeded()

        case .tag(let tag), .current(let tag):
            viewModel.process(action: .select(tag.name))
            setTwin(of: row, selected: true)
        }
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        guard let row = dataSource.itemIdentifier(for: indexPath), let tag = row.tag else { return }
        viewModel.process(action: .deselect(tag.name))
        setTwin(of: row, selected: false)
    }

    func tableView(_ tableView: UITableView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        return true
    }
}

extension TagPickerViewController: UISearchBarDelegate {
    /// Pasted text is split into tags as desktop does: at line breaks, or at commas or semicolons after asking.
    func searchBar(_ searchBar: UISearchBar, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // Typing adds a character at a time, while pasting adds text
        guard text.count > 1, let current = searchBar.text, let range = Range(range, in: current) else { return true }
        let combined = current.replacingCharacters(in: range, with: text)

        let lines = TagSplitterView.lines(in: combined)
        if lines.count > 1 {
            if lines.contains(where: { $0.count > TagSplitterView.maxLength }) {
                showSplitter(for: combined, allowsKeepingWhole: false)
            } else {
                addTags(lines)
            }
            return false
        }

        if TagSplitterView.pasteDelimiter(in: combined) != nil || combined.trimmingCharacters(in: .whitespacesAndNewlines).count > TagSplitterView.maxLength {
            showSplitter(for: combined, allowsKeepingWhole: true)
            return false
        }
        return true
    }
}
