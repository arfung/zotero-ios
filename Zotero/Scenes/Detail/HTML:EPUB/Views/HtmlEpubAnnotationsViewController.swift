//
//  HtmlEpubAnnotationsViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 05.10.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

class HtmlEpubAnnotationsViewController: UIViewController {
    private static let cellId = "AnnotationCell"
    private let viewModel: ViewModel<HtmlEpubReaderActionHandler>
    private let updateQueue: DispatchQueue
    private let disposeBag: DisposeBag

    private weak var tableView: UITableView!
    private weak var toolbarContainer: UIView!
    private weak var toolbar: UIToolbar!
    private weak var deleteBarButton: UIBarButtonItem?
    private weak var mergeBarButton: UIBarButtonItem?
    private weak var tagsBarButton: UIBarButtonItem?
    private var dataSource: TableViewDiffableDataSource<Int, String>!
    private var searchController: UISearchController!
    weak var coordinatorDelegate: ReaderSidebarCoordinatorDelegate?
    weak var parentDelegate: HtmlEpubReaderContainerDelegate?

    init(viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        self.viewModel = viewModel
        updateQueue = DispatchQueue(label: "org.zotero.HtmlEpubAnnotationsViewController.UpdateQueue")
        disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .systemGray6
        setupViews()
        setupSearchController()
        setupDataSource()
        setupObserving()
        setupToolbar(
            filterEnabled: !viewModel.state.annotations.isEmpty,
            filterOn: (viewModel.state.annotationFilter != nil),
            editingEnabled: viewModel.state.sidebarEditingEnabled,
            deletionEnabled: viewModel.state.deletionEnabled
        )

        if !viewModel.state.annotations.isEmpty {
            updateUI(state: viewModel.state, animatedDifferences: false)
        }

        func setupObserving() {
            parentDelegate?.annotationPreviewRendered?
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] key, image in
                    guard let self else { return }
                    for case let cell as AnnotationCell in tableView.visibleCells where cell.key == key {
                        cell.updatePreview(image: image)
                    }
                })
                .disposed(by: disposeBag)

            viewModel.stateObservable
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] state in
                    self?.update(state: state)
                })
                .disposed(by: disposeBag)
        }

        func setupSearchController() {
            let insets = UIEdgeInsets(
                top: PDFReaderLayout.searchBarVerticalInset,
                left: PDFReaderLayout.annotationLayout.horizontalInset,
                bottom: PDFReaderLayout.searchBarVerticalInset - PDFReaderLayout.cellSelectionLineWidth,
                right: PDFReaderLayout.annotationLayout.horizontalInset
            )

            var frame = tableView.frame
            frame.size.height = 65

            let searchBar = SearchBar(frame: frame, insets: insets, cornerRadius: 10)
            searchBar.text
                .observe(on: MainScheduler.instance)
                .debounce(.milliseconds(150), scheduler: MainScheduler.instance)
                .subscribe(onNext: { [weak self] text in
                    self?.viewModel.process(action: .searchAnnotations(text))
                })
                .disposed(by: disposeBag)
            tableView.tableHeaderView = searchBar
        }

        func setupViews() {
            let tableView = UITableView(frame: self.view.bounds, style: .plain)
            tableView.translatesAutoresizingMaskIntoConstraints = false
            tableView.delegate = self
            tableView.separatorStyle = .none
            tableView.backgroundColor = .systemGray6
            tableView.backgroundView?.backgroundColor = .systemGray6
            tableView.register(AnnotationCell.self, forCellReuseIdentifier: Self.cellId)
            tableView.allowsMultipleSelectionDuringEditing = true
            // Annotations can be dragged onto a tag of the tag selector, in another window
            tableView.dragDelegate = self
            view.addSubview(tableView)
            self.tableView = tableView

            let toolbarContainer = UIView()
            toolbarContainer.isHidden = !viewModel.state.library.metadataEditable
            toolbarContainer.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(toolbarContainer)
            self.toolbarContainer = toolbarContainer

            let toolbar = UIToolbar()
            toolbarContainer.backgroundColor = toolbar.backgroundColor
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            toolbarContainer.addSubview(toolbar)
            self.toolbar = toolbar

            NSLayoutConstraint.activate([
                view.safeAreaLayoutGuide.topAnchor.constraint(equalTo: tableView.topAnchor),
                tableView.bottomAnchor.constraint(equalTo: toolbarContainer.topAnchor),
                view.safeAreaLayoutGuide.leadingAnchor.constraint(equalTo: tableView.leadingAnchor),
                view.safeAreaLayoutGuide.trailingAnchor.constraint(equalTo: tableView.trailingAnchor),
                toolbarContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                toolbarContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                toolbarContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                toolbar.topAnchor.constraint(equalTo: toolbarContainer.topAnchor),
                toolbar.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
                toolbar.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
                toolbar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
            ])
        }

        func setupDataSource() {
            dataSource = TableViewDiffableDataSource(tableView: tableView, cellProvider: { [weak self] tableView, indexPath, key in
                let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellId, for: indexPath)

                if let self, let cell = cell as? AnnotationCell, let annotation = viewModel.state.annotations[key] {
                    cell.contentView.backgroundColor = self.view.backgroundColor
                    setup(cell: cell, with: annotation, state: viewModel.state)
                }

                return cell
            })

            dataSource.canEditRow = { _ in
                return true
            }
            dataSource.commitEditingStyle = { [weak self] editingStyle, indexPath in
                guard let self, editingStyle == .delete, let key = dataSource.itemIdentifier(for: indexPath) else { return }
                viewModel.process(action: .removeAnnotation(key))
            }
        }

        func setup(cell: AnnotationCell, with annotation: HtmlEpubAnnotation, state: HtmlEpubReaderState) {
            let selected = annotation.key == state.selectedAnnotationKey
            let comment = AnnotationView.Comment(attributedString: loadAttributedComment(for: annotation), isActive: state.selectedAnnotationCommentActive)

            // TODO: - add attributed text
            let text = annotation.text.flatMap({ NSAttributedString(string: $0) })
            let reconfiguringForSameAnnotation = annotation.key == cell.key
            cell.setup(
                with: annotation,
                text: text,
                comment: comment,
                preview: parentDelegate?.annotationPreview(for: annotation.key),
                selected: selected,
                availableWidth: tableView.bounds.width > 0 ? tableView.bounds.width : PDFReaderLayout.sidebarColumnWidth,
                library: state.library,
                isEditing: false,
                currentUserId: state.userId,
                state: state
            )
            if !reconfiguringForSameAnnotation {
                let actionSubscription = cell.actionPublisher.subscribe(onNext: { [weak self] action in
                    self?.perform(action: action, annotationKey: annotation.key)
                })
                _ = cell.disposeBag?.insert(actionSubscription)
            }
            // Otherwise, reconfigured cells do not have their prepareForReuse method called, so observing is already set up.
        }
        
        func loadAttributedComment(for annotation: HtmlEpubAnnotation) -> NSAttributedString? {
            let comment = annotation.comment

            guard !comment.isEmpty else { return nil }

            if let attributedComment = viewModel.state.comments[annotation.key] {
                return attributedComment
            }

            viewModel.process(action: .parseAndCacheComment(key: annotation.key, comment: comment))
            return viewModel.state.comments[annotation.key]
        }
    }

    private func update(state: HtmlEpubReaderState) {
        let isVisible = parentDelegate?.isSidebarVisible ?? false
        reloadIfNeeded(for: state, isVisible: isVisible) { [weak self] in
            guard let self else { return }

            if state.changes.contains(.filter) || state.changes.contains(.annotations) || state.changes.contains(.sidebarEditing) {
                setupToolbar(
                    filterEnabled: !state.annotations.isEmpty,
                    filterOn: (state.annotationFilter != nil),
                    editingEnabled: state.sidebarEditingEnabled,
                    deletionEnabled: state.deletionEnabled
                )
            }

            if let key = state.focusSidebarKey, let indexPath = dataSource.indexPath(for: key) {
                tableView.selectRow(at: indexPath, animated: isVisible, scrollPosition: .middle)
            }

            if state.changes.contains(.sidebarEditingSelection) {
                deleteBarButton?.isEnabled = state.deletionEnabled
                mergeBarButton?.isEnabled = mergeableSelection(in: state) != nil
                tagsBarButton?.isEnabled = !taggableSelection(in: state).isEmpty
            }
        }

        /// Reloads tableView if needed, based on new state. Calls completion either when reloading finished or when there was no reload.
        /// - parameter state: Current state.
        /// - parameter completion: Called after reload was performed or even if there was no reload.
        func reloadIfNeeded(for state: HtmlEpubReaderState, isVisible: Bool, completion: @escaping () -> Void) {
            if state.changes.contains(.sidebarEditing) {
                tableView.setEditing(state.sidebarEditingEnabled, animated: isVisible)
            }

            if state.changes.contains(.annotations) {
                updateUI(state: state, animatedDifferences: isVisible, completion: completion)
                return
            }

            if state.changes.contains(.selection) || state.changes.contains(.activeComment) {
                var keys = state.updatedAnnotationKeys ?? []
                if let key = state.selectedAnnotationKey, !keys.contains(key) {
                    keys.append(key)
                }
                if !keys.isEmpty {
                    let keysToReconfigure = keys
                    updateQueue.async { [weak self] in
                        guard let self else { return }
                        var snapshot = dataSource.snapshot()
                        // Filter any item identifiers not existing already in the snapshot. These will be added in a subsequent update.
                        let existingKeys = keysToReconfigure.filter({ snapshot.itemIdentifiers.contains($0) })
                        if !existingKeys.isEmpty {
                            snapshot.reconfigureItems(existingKeys)
                        }
                        dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
                            guard let self else { return }
                            focusSelectedCell()
                            completion()
                        }
                    }
                    return
                }
            }

            completion()
        }
    }

    private func updateUI(state: HtmlEpubReaderState, animatedDifferences: Bool = true, completion: (() -> Void)? = nil) {
        updateQueue.async { [weak self] in
            guard let self else { return }
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            // Annotations which the reader can't anchor are not listed. Filtered here rather than in the state, because
            // the state's keys are kept aligned with the observed database results to apply their changes by index.
            snapshot.appendItems(state.sortedKeys.filter({ key in
                guard let type = state.annotations[key]?.type else { return false }
                return state.kind.supports(annotationType: type)
            }))
            if let keys = state.updatedAnnotationKeys?.filter({ snapshot.itemIdentifiers.contains($0) }), !keys.isEmpty {
                snapshot.reconfigureItems(keys)
            }
            dataSource.apply(snapshot, animatingDifferences: animatedDifferences, completion: completion)
        }
    }

    private func perform(action: AnnotationView.Action, annotationKey: String) {
        let state = viewModel.state

        guard state.library.metadataEditable, let annotation = state.annotations[annotationKey] else { return }

        switch action {
        case .tags:
            guard annotation.isAuthor else { return }
            let selected = Set(annotation.tags.map({ $0.name }))
            coordinatorDelegate?.showTagPicker(
                libraryId: state.library.identifier,
                selected: selected,
                userInterfaceStyle: viewModel.state.settings.appearance.userInterfaceStyle,
                picked: { [weak self] tags in
                    self?.viewModel.process(action: .setTags(key: annotation.key, tags: tags))
                }
            )

        case .options(let sender):
            guard let sender else { return }
            let key = annotation.key
            let type = annotation.type
            let fontSize = annotation.fontSize
            coordinatorDelegate?.showCellOptions(
                for: annotation,
                userId: viewModel.state.userId,
                library: viewModel.state.library,
                highlightFont: viewModel.state.textFont,
                allowsPageLabelEditing: viewModel.state.allowsPageLabelEditing,
                sender: sender,
                userInterfaceStyle: viewModel.state.settings.appearance.userInterfaceStyle,
                saveAction: { [weak self] data in
                    guard let self else { return }
                    let updateProperties = { [weak self] in
                        self?.viewModel.process(
                            action: .updateAnnotationProperties(
                                key: key,
                                type: data.type,
                                color: data.color,
                                lineWidth: data.lineWidth,
                                highlightText: data.highlightText,
                                highlightFont: data.highlightFont
                            )
                        )
                    }
                    guard type == .freeText, let newSize = data.fontSize, newSize > 0, newSize != fontSize else {
                        updateProperties()
                        return
                    }
                    // The reader saves the whole annotation with the font size, including the color it has. The other properties are updated once
                    // that save is stored, so that it doesn't undo them. If the save doesn't come, they're updated anyway.
                    viewModel.stateObservable
                        .filter({ $0.annotations[key]?.fontSize != fontSize })
                        .map({ _ in () })
                        .take(1)
                        .timeout(.seconds(5), other: Observable.just(()), scheduler: MainScheduler.instance)
                        .observe(on: MainScheduler.instance)
                        .subscribe(onNext: { _ in
                            updateProperties()
                        })
                        .disposed(by: disposeBag)
                    parentDelegate?.setTextAnnotationFontSize(key: key, size: newSize)
                },
                deleteAction: { [weak self] in
                    self?.viewModel.process(action: .removeAnnotation(key))
                }
            )

        case .setComment(let comment):
            viewModel.process(action: .setComment(key: annotation.key, comment: comment))

        case .reloadHeight:
            reconfigureSelectedCellIfAny()

        case .setCommentActive(let isActive):
            viewModel.process(action: .setCommentActive(isActive))

        case .done:
            break // Done button doesn't appear here
        }

        func reconfigureSelectedCellIfAny() {
            guard let key = viewModel.state.selectedAnnotationKey else { return }
            updateQueue.async { [weak self] in
                guard let self else { return }
                var snapshot = dataSource.snapshot()
                guard snapshot.itemIdentifiers.contains(key) else { return }
                snapshot.reconfigureItems([key])
                dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
                    self?.focusSelectedCell()
                }
            }
        }
    }

    /// Scrolls to selected cell if it's not visible.
    private func focusSelectedCell() {
        guard !viewModel.state.sidebarEditingEnabled, let indexPath = tableView.indexPathForSelectedRow else { return }

        let cellFrame = tableView.rectForRow(at: indexPath)
        let cellBottom = cellFrame.maxY - tableView.contentOffset.y
        let tableViewBottom = tableView.superview!.bounds.maxY - tableView.contentInset.bottom
        let safeAreaTop = tableView.superview!.safeAreaInsets.top

        // Scroll either when cell bottom is below keyboard or cell top is not visible on screen
        if cellBottom > tableViewBottom || cellFrame.minY < (safeAreaTop + tableView.contentOffset.y) {
            // Scroll to top if cell is smaller than visible screen, so that it's fully visible, otherwise scroll to bottom.
            let position: UITableView.ScrollPosition = cellFrame.height + safeAreaTop < tableViewBottom ? .top : .bottom
            tableView.scrollToRow(at: indexPath, at: position, animated: false)
        }
    }

    /// Keys of the selected annotations if they can be merged: at least two editable ink annotations of the same page and color.
    private func mergeableSelection(in state: HtmlEpubReaderState) -> [String]? {
        let keys = state.selectedAnnotationsDuringEditing
        guard keys.count > 1 else { return nil }
        var page: Int?
        var color: String?
        for key in keys {
            guard let annotation = state.annotations[key],
                  annotation.type == .ink,
                  annotation.editability(currentUserId: state.userId, library: state.library) == .editable,
                  let annotationPage = annotation.position["pageIndex"] as? Int
            else { return nil }
            if let page, page != annotationPage { return nil }
            if let color, color != annotation.color { return nil }
            page = annotationPage
            color = annotation.color
        }
        return Array(keys)
    }

    /// Keys of the selected annotations whose tags can be edited.
    private func taggableSelection(in state: HtmlEpubReaderState) -> [String] {
        guard state.library.metadataEditable else { return [] }
        return state.selectedAnnotationsDuringEditing.filter({ state.annotations[$0]?.isAuthor == true })
    }

    /// Adds tags to every selected annotation, as dropping annotations on a tag does on desktop.
    private func addTagsToSelection() {
        let state = viewModel.state
        let keys = taggableSelection(in: state)
        guard !keys.isEmpty else { return }
        coordinatorDelegate?.showTagPicker(
            libraryId: state.library.identifier,
            selected: [],
            userInterfaceStyle: state.settings.appearance.userInterfaceStyle,
            picked: { [weak self] picked in
                guard let self, !picked.isEmpty else { return }
                for key in keys {
                    guard let annotation = viewModel.state.annotations[key] else { continue }
                    var tags = annotation.tags
                    for tag in picked where !tags.contains(where: { $0.name == tag.name }) {
                        tags.append(tag)
                    }
                    guard tags.count != annotation.tags.count else { continue }
                    viewModel.process(action: .setTags(key: key, tags: tags))
                }
            }
        )
    }

    private func setupToolbar(filterEnabled: Bool, filterOn: Bool, editingEnabled: Bool, deletionEnabled: Bool) {
        guard !toolbarContainer.isHidden else { return }

        var items: [UIBarButtonItem] = [.flexibleSpace()]

        if editingEnabled {
            let delete = UIBarButtonItem(title: L10n.delete, style: .plain, target: nil, action: nil)
            delete.isEnabled = deletionEnabled
            delete.rx.tap
                .subscribe(onNext: { [weak self] _ in
                    guard let self, viewModel.state.sidebarEditingEnabled else { return }
                    viewModel.process(action: .removeSelectedAnnotations)
                })
                .disposed(by: disposeBag)
            if viewModel.state.isPdfDocument {
                let merge = UIBarButtonItem(title: L10n.Pdf.AnnotationsSidebar.merge, style: .plain, target: nil, action: nil)
                merge.isEnabled = mergeableSelection(in: viewModel.state) != nil
                merge.rx.tap
                    .subscribe(onNext: { [weak self] _ in
                        guard let self, viewModel.state.sidebarEditingEnabled, let keys = mergeableSelection(in: viewModel.state) else { return }
                        parentDelegate?.mergeAnnotations(keys: keys)
                        viewModel.process(action: .setSidebarEditingEnabled(false))
                    })
                    .disposed(by: disposeBag)
                items.append(merge)
                mergeBarButton = merge
            } else {
                mergeBarButton = nil
            }
            let tags = UIBarButtonItem(title: L10n.Tags.addToSelected, style: .plain, target: nil, action: nil)
            tags.isEnabled = !taggableSelection(in: viewModel.state).isEmpty
            tags.rx.tap
                .subscribe(onNext: { [weak self] _ in
                    guard let self, viewModel.state.sidebarEditingEnabled else { return }
                    addTagsToSelection()
                })
                .disposed(by: disposeBag)
            items.insert(tags, at: 0)
            tagsBarButton = tags
            items.append(delete)
            deleteBarButton = delete
        } else if filterEnabled {
            deleteBarButton = nil
            mergeBarButton = nil
            tagsBarButton = nil

            let filterImageName = filterOn ? "line.horizontal.3.decrease.circle.fill" : "line.horizontal.3.decrease.circle"
            let filter = UIBarButtonItem(image: UIImage(systemName: filterImageName), style: .plain, target: nil, action: nil)
            filter.rx.tap
                .subscribe(onNext: { [weak self, weak filter] _ in
                    guard let self, let filter else { return }
                    showFilterPopup(from: filter, viewModel: viewModel, coordinatorDelegate: coordinatorDelegate)
                })
                .disposed(by: disposeBag)
            items.insert(filter, at: 0)
        }

        let select = UIBarButtonItem(title: (editingEnabled ? L10n.done : L10n.select), style: .plain, target: nil, action: nil)
        select.rx.tap
            .subscribe(onNext: { [weak self] _ in
                self?.viewModel.process(action: .setSidebarEditingEnabled(!editingEnabled))
            })
            .disposed(by: disposeBag)
        items.append(select)

        toolbar.items = items

        func showFilterPopup(from barButton: UIBarButtonItem, viewModel: ViewModel<HtmlEpubReaderActionHandler>, coordinatorDelegate: ReaderSidebarCoordinatorDelegate?) {
            var colors: Set<String> = []
            var tags: Set<Tag> = []

            for (_, annotation) in viewModel.state.annotations {
                colors.insert(annotation.color)
                for tag in annotation.tags {
                    tags.insert(tag)
                }
            }

            let sortedTags = tags.sorted(by: { lTag, rTag -> Bool in
                if lTag.color.isEmpty == rTag.color.isEmpty {
                    return lTag.name.localizedCaseInsensitiveCompare(rTag.name) == .orderedAscending
                }
                if !lTag.color.isEmpty && rTag.color.isEmpty {
                    return true
                }
                return false
            })
            var sortedColors: [String] = []
            AnnotationsConfig.allColors.forEach { color in
                if colors.contains(color) {
                    sortedColors.append(color)
                }
            }

            coordinatorDelegate?.showFilterPopup(
                from: barButton,
                filter: viewModel.state.annotationFilter,
                availableColors: sortedColors,
                availableTags: sortedTags,
                userInterfaceStyle: viewModel.state.settings.appearance.userInterfaceStyle,
                completed: { [weak self] filter in
                    self?.viewModel.process(action: .changeFilter(filter))
                }
            )
        }
    }
}

extension HtmlEpubAnnotationsViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let key = dataSource.itemIdentifier(for: indexPath) else { return }
        if viewModel.state.sidebarEditingEnabled {
            viewModel.process(action: .selectAnnotationDuringEditing(key: key))
        } else {
            viewModel.process(action: .selectAnnotationFromSidebar(key: key))
        }
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        guard let key = dataSource.itemIdentifier(for: indexPath) else { return }
        viewModel.process(action: .deselectAnnotationDuringEditing(key))
    }
    
    func tableView(_ tableView: UITableView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        return tableView.isEditing
    }
}

extension HtmlEpubAnnotationsViewController: UITableViewDragDelegate {
    func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        let context = DragDropController.AnnotationsLocalContext(libraryIdentifier: viewModel.state.library.identifier)
        session.localContext = context
        return dragItems(at: indexPath, context: context)
    }

    func tableView(_ tableView: UITableView, itemsForAddingTo session: UIDragSession, at indexPath: IndexPath, point: CGPoint) -> [UIDragItem] {
        guard let context = session.localContext as? DragDropController.AnnotationsLocalContext else { return [] }
        return dragItems(at: indexPath, context: context)
    }

    /// Annotations whose tags can be edited, other than the selected one whose comment may be being edited. Other apps get the annotation's
    /// text.
    private func dragItems(at indexPath: IndexPath, context: DragDropController.AnnotationsLocalContext) -> [UIDragItem] {
        let state = viewModel.state
        guard state.library.metadataEditable,
              let key = dataSource.itemIdentifier(for: indexPath),
              key != state.selectedAnnotationKey,
              let annotation = state.annotations[key],
              annotation.isAuthor,
              context.add(key: key)
        else { return [] }
        let text = [annotation.text, annotation.comment].compactMap({ $0 }).filter({ !$0.isEmpty }).joined(separator: "\n\n")
        let item = UIDragItem(itemProvider: NSItemProvider(object: text as NSString))
        item.localObject = key
        return [item]
    }
}
