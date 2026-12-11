//
//  TagFilterViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 08.03.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RealmSwift
import RxSwift

class TagFilterViewController: UIViewController {
    enum Context {
        case masterBottomSheet
        case filterScreen

        /// The search bar scrolls away with the tags, over which it needs an opaque background.
        var scrollsSearchBarWithTags: Bool {
            switch self {
            case .masterBottomSheet:
                return true

            case .filterScreen:
                return false
            }
        }
    }

    private(set) weak var searchBar: UISearchBar!
    private weak var collectionView: UICollectionView!
    private weak var searchBarTopConstraint: NSLayoutConstraint!
    private weak var optionsButton: UIButton!
    weak var delegate: FiltersDelegate?
    private var searchBarScrollEnabled: Bool
    /// Height of the search bar, which differs between system versions.
    private var searchBarHeight: CGFloat = TagFilterViewController.defaultSearchBarHeight

    private static let cellId = "TagFilterCell"
    private static let defaultSearchBarHeight: CGFloat = 56
    private static let searchBarTopOffset: CGFloat = -10
    private static let searchBarBottomOffset: CGFloat = -8
    private let viewModel: ViewModel<TagFilterActionHandler>
    private let context: Context
    private let disposeBag: DisposeBag

    init(viewModel: ViewModel<TagFilterActionHandler>, context: Context) {
        self.viewModel = viewModel
        self.context = context
        searchBarScrollEnabled = context.scrollsSearchBarWithTags
        disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = backgroundColor
        // The search bar slides out above the top edge when tags are scrolled. It must not cover whatever is above this view.
        view.clipsToBounds = true
        setupViews()

        viewModel.stateObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                self?.update(to: state)
            })
            .disposed(by: disposeBag)

        func setupViews() {
            let searchBar = UISearchBar()
            searchBar.placeholder = L10n.TagPicker.searchPlaceholder
            searchBar.backgroundColor = backgroundColor
            searchBar.backgroundImage = UIImage()
            if context == .filterScreen {
                // An empty background image doesn't hide the bar's own background on every device (an iPhone Duo with iOS 27.3 still draws it
                // as a dark box on the sheet), the minimal style has none
                searchBar.searchBarStyle = .minimal
            }
            searchBar.delegate = self
            self.searchBar = searchBar
            let intrinsicHeight = searchBar.intrinsicContentSize.height
            if intrinsicHeight > 0 {
                searchBarHeight = intrinsicHeight
            }

            searchBar.rx.text.observe(on: MainScheduler.instance)
                .skip(1)
                .debounce(.milliseconds(150), scheduler: MainScheduler.instance)
                .subscribe(onNext: { [weak viewModel] text in
                    viewModel?.process(action: .search(text ?? ""))
                })
                .disposed(by: disposeBag)

            var optionsConfiguration = UIButton.Configuration.plain()
            optionsConfiguration.image = UIImage(systemName: "ellipsis")
            optionsConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
            optionsConfiguration.baseForegroundColor = Asset.Colors.zoteroBlueWithDarkMode.color
            let optionsButton = UIButton()
            optionsButton.configuration = optionsConfiguration
            optionsButton.showsMenuAsPrimaryAction = true
            optionsButton.menu = createOptionsMenu(with: viewModel.state)
            self.optionsButton = optionsButton

            let searchContainer = UIStackView(arrangedSubviews: [searchBar, optionsButton])
            searchContainer.translatesAutoresizingMaskIntoConstraints = false
            searchContainer.axis = .horizontal
            view.addSubview(searchContainer)

            let layout = TagsFlowLayout(
                maxWidth: view.frame.width,
                minimumInteritemSpacing: 8,
                minimumLineSpacing: 8,
                sectionInset: UIEdgeInsets(
                    top: context.scrollsSearchBarWithTags ? (searchBarHeight + Self.searchBarTopOffset + Self.searchBarBottomOffset) : 0,
                    left: 10,
                    bottom: 8,
                    right: 10
                )
            )
            let collectionView = UICollectionView(frame: CGRect(), collectionViewLayout: layout)
            collectionView.translatesAutoresizingMaskIntoConstraints = false
            collectionView.delegate = self
            collectionView.dataSource = self
            collectionView.allowsMultipleSelection = true
            collectionView.backgroundColor = backgroundColor
            collectionView.layer.masksToBounds = true
            collectionView.register(UINib(nibName: Self.cellId, bundle: nil), forCellWithReuseIdentifier: Self.cellId)
            self.collectionView = collectionView
            view.insertSubview(collectionView, belowSubview: searchContainer)

            collectionView.dropDelegate = self
            if context == .filterScreen {
                collectionView.keyboardDismissMode = .onDrag
            }

            let searchBarTop = searchContainer.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.searchBarTopOffset)

            NSLayoutConstraint.activate([
                searchContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
                view.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: 10),
                searchBarTop,
                context.scrollsSearchBarWithTags
                    ? collectionView.topAnchor.constraint(equalTo: view.topAnchor)
                    : collectionView.topAnchor.constraint(equalTo: searchContainer.bottomAnchor),
                collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor)
            ])

            searchBarTopConstraint = searchBarTop
        }
    }

    /// In the filter screen the tags sit on the screen's own background (Liquid Glass in a sheet from iOS 26), which their own background would
    /// cover with a box of a different color. Without a background the search bar can't scroll over the tags, so there it stays above them.
    private var backgroundColor: UIColor {
        switch context {
        case .masterBottomSheet:
            return .systemBackground

        case .filterScreen:
            return .clear
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        guard context == .masterBottomSheet else { return }
        let height = searchBarHeight + Self.searchBarTopOffset
        collectionView.setContentOffset(CGPoint(x: 0, y: height), animated: false)
    }

    private func update(to state: TagFilterState) {
        if state.changes.contains(.selection) {
            optionsButton.menu = createOptionsMenu(with: state)
            delegate?.tagSelectionDidChange(selected: state.selectedTags)
        }

        if state.changes.contains(.tags) {
            optionsButton.menu = createOptionsMenu(with: state)
            collectionView.reloadData()
            fixSelectionIfNeeded(selected: state.selectedTags)
        }

        if state.changes.contains(.options) {
            optionsButton.menu = createOptionsMenu(with: state)
            delegate?.tagOptionsDidChange()
        }

        if let count = state.automaticCount {
            confirmDeletion(count: count)
        }

        if let error = state.error {
            // TODO: - show error
        }

        func fixSelectionIfNeeded(selected: Set<String>) {
            guard let selectedIndexPaths = collectionView.indexPathsForSelectedItems else { return }

            var currentlySelected: Set<String> = []
            for indexPath in selectedIndexPaths {
                guard let name = tag(for: indexPath)?.tag.name else { continue }
                currentlySelected.insert(name)
            }

            guard selected != currentlySelected else { return }

            for indexPath in selectedIndexPaths {
                collectionView.deselectItem(at: indexPath, animated: false)
                (collectionView.cellForItem(at: indexPath) as? TagFilterCell)?.set(selected: false)
            }

            for (idx, tag) in viewModel.state.tags.enumerated() {
                guard selected.contains(tag.tag.name) else { continue }

                let indexPath = IndexPath(row: idx, section: 0)
                collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
                (collectionView.cellForItem(at: indexPath) as? TagFilterCell)?.set(selected: true)
            }
        }

        func confirmDeletion(count: Int) {
            let controller = UIAlertController(title: L10n.TagPicker.confirmDeletionQuestion, message: L10n.TagPicker.confirmDeletion(count), preferredStyle: .alert)
            controller.addAction(UIAlertAction(title: L10n.ok, style: .destructive, handler: { [weak self] _ in
                guard let self, let libraryId = delegate?.currentLibrary.identifier else { return }
                viewModel.process(action: .deleteAutomatic(libraryId))
            }))
            controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
            present(controller, animated: true)
        }
    }

    private func snapSearchBarToAppropriatePosition(scrollView: UIScrollView) {
        guard context.scrollsSearchBarWithTags else { return }
        let height = searchBarHeight + Self.searchBarTopOffset
        guard scrollView.contentOffset.y > 0 && scrollView.contentOffset.y < height else { return }
        let offset = scrollView.contentOffset.y > (height / 2) ? CGPoint(x: 0, y: height) : CGPoint()
        collectionView.setContentOffset(offset, animated: true)
    }

    private func createOptionsMenu(with state: TagFilterState) -> UIMenu {
        let deselectAction = UIAction(title: L10n.TagPicker.deselectAll, attributes: (state.selectedTags.isEmpty ? .disabled : []), handler: { [weak viewModel] _ in
            viewModel?.process(action: .deselectAll)
        })
        let selectionTitle = L10n.TagPicker.tagsSelected(state.selectedTags.count)
        let selectionCount = UIAction(title: selectionTitle, attributes: .disabled, handler: { _ in })
        let deselectMenu = UIMenu(options: .displayInline, children: [selectionCount, deselectAction].orderedMenuChildren(for: traitCollection))

        let showAutomatic = UIAction(title: L10n.TagPicker.showAuto, state: (state.showAutomatic ? .on : .off)) { [weak viewModel] _ in
            guard let viewModel else { return }
            viewModel.process(action: .setShowAutomatic(!viewModel.state.showAutomatic))
        }
        let displayAll = UIAction(title: L10n.TagPicker.showAll, state: (state.displayAll ? .on : .off)) { [weak viewModel] _ in
            guard let viewModel else { return }
            viewModel.process(action: .setDisplayAll(!viewModel.state.displayAll))
        }
        var options: [UIAction] = [showAutomatic, displayAll]
        let optionsMenu = UIMenu(options: .displayInline, children: options.orderedMenuChildren(for: traitCollection))

        let deleteAutomatic = UIAction(title: L10n.TagPicker.deleteAutomatic, attributes: .destructive) { [weak self] _ in
            guard let self, let libraryId = delegate?.currentLibrary.identifier else { return }
            viewModel.process(action: .loadAutomaticCount(libraryId))
        }
        let deleteMenu = UIMenu(options: .displayInline, children: [deleteAutomatic])

        return UIMenu(children: [deselectMenu, optionsMenu, deleteMenu].orderedMenuChildren(for: traitCollection))
    }
}

extension TagFilterViewController: UICollectionViewDataSource {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        return 1
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return viewModel.state.tags.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.cellId, for: indexPath)
        if let cell = cell as? TagFilterCell, let flowLayout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout, let tag = tag(for: indexPath) {
            cell.maxWidth = collectionView.frame.width - flowLayout.sectionInset.left - flowLayout.sectionInset.right - collectionView.contentInset.left - collectionView.contentInset.right - 20
            let color: UIColor = tag.tag.color.isEmpty ? .label : UIColor(hex: tag.tag.color)
            cell.setup(with: tag.tag.name, color: color, bolded: !tag.tag.color.isEmpty, isActive: tag.isActive)
        }
        return cell
    }

    private func tag(for indexPath: IndexPath) -> TagFilterState.FilterTag? {
        guard indexPath.row < viewModel.state.tags.count else { return nil }
        return viewModel.state.tags[indexPath.row]
    }
}

extension TagFilterViewController: UICollectionViewDropDelegate {
    /// Items dragged from the items list, or annotations dragged from the sidebar of a reader (in another window).
    private func draggedKeys(in session: UIDropSession) -> (keys: Set<String>, libraryId: LibraryIdentifier)? {
        switch session.localDragSession?.localContext {
        case let context as DragDropController.LocalContext:
            return context.keys.isEmpty ? nil : (context.keys, context.libraryIdentifier)

        case let context as DragDropController.AnnotationsLocalContext:
            return context.keys.isEmpty ? nil : (context.keys, context.libraryIdentifier)

        default:
            return nil
        }
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        guard let library = delegate?.currentLibrary,
              library.metadataEditable,
              let dragged = draggedKeys(in: session),
              dragged.libraryId == library.identifier,
              let destinationIndexPath,
              destinationIndexPath.row < viewModel.state.tags.count
        else { return UICollectionViewDropProposal(operation: .forbidden) }
        return UICollectionViewDropProposal(operation: .copy, intent: .insertIntoDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let indexPath = coordinator.destinationIndexPath, let tag = tag(for: indexPath) else { return }
        switch coordinator.proposal.operation {
        case .copy:
            guard let dragged = draggedKeys(in: coordinator.session) else { break }
            viewModel.process(action: .assignTag(name: tag.tag.name, toItemKeys: dragged.keys, libraryId: dragged.libraryId))

        default:
            break
        }
    }
}

extension TagFilterViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let tag = tag(for: indexPath), tag.isActive else { return }
        viewModel.process(action: .select(tag.tag.name))
        (collectionView.cellForItem(at: indexPath) as? TagFilterCell)?.set(selected: true)
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        guard let tag = tag(for: indexPath) else { return }
        viewModel.process(action: .deselect(tag.tag.name))
        (collectionView.cellForItem(at: indexPath) as? TagFilterCell)?.set(selected: false)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1,
              let tag = tag(for: indexPaths[0])?.tag,
              let library = delegate?.currentLibrary,
              library.metadataEditable
        else { return nil }
        let libraryId = library.identifier
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            let assignColor = UIAction(title: L10n.Tags.assignColor, image: UIImage(systemName: "paintpalette")) { _ in
                self?.showColorChooser(for: tag, libraryId: libraryId)
            }
            let rename = UIAction(title: L10n.Tags.rename, image: UIImage(systemName: "pencil")) { _ in
                self?.showRenamePrompt(for: tag, libraryId: libraryId)
            }
            let split = UIAction(title: L10n.Tags.split, image: UIImage(systemName: "scissors")) { _ in
                self?.showSplitter(for: tag, libraryId: libraryId)
            }
            let delete = UIAction(title: L10n.Tags.delete, image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                self?.showDeletePrompt(for: tag, libraryId: libraryId)
            }
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: [assignColor, rename, split]),
                UIMenu(options: .displayInline, children: [delete])
            ])
        })
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard searchBarScrollEnabled else { return }
        searchBarTopConstraint.constant = Self.searchBarTopOffset - scrollView.contentOffset.y
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard !decelerate else { return }
        snapSearchBarToAppropriatePosition(scrollView: scrollView)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        snapSearchBarToAppropriatePosition(scrollView: scrollView)
    }
}

// MARK: - Editing tags

extension TagFilterViewController {
    private func showColorChooser(for tag: Tag, libraryId: LibraryIdentifier) {
        let colored = viewModel.state.coloredTags
        let currentPosition = colored.firstIndex(where: { $0.name == tag.name })
        if currentPosition == nil && colored.count >= TagColorsSyncState.maxColoredTags {
            let controller = UIAlertController(title: nil, message: L10n.Tags.maxColored(TagColorsSyncState.maxColoredTags), preferredStyle: .alert)
            controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel))
            present(controller, animated: true)
            return
        }
        let view = TagColorChooserView(
            tagName: tag.name,
            currentColor: tag.color.isEmpty ? nil : tag.color,
            currentPosition: currentPosition,
            coloredCount: colored.count,
            usedColors: colored.filter({ $0.name != tag.name }).map({ $0.color }),
            completion: { [weak self] result in
                guard let self else { return }
                dismiss(animated: true)
                switch result {
                case .set(let color, let position):
                    viewModel.process(action: .setTagColor(name: tag.name, color: color, position: position, libraryId: libraryId))

                case .remove:
                    viewModel.process(action: .setTagColor(name: tag.name, color: nil, position: nil, libraryId: libraryId))

                case nil:
                    break
                }
            }
        )
        presentTagEditingSheet(view, large: false)
    }

    private func showRenamePrompt(for tag: Tag, libraryId: LibraryIdentifier) {
        let controller = UIAlertController(title: L10n.Tags.renameTitle, message: L10n.Tags.renameMessage, preferredStyle: .alert)
        let save = UIAlertAction(title: L10n.save, style: .default) { [weak self, weak controller] _ in
            guard let name = controller?.textFields?.first?.text else { return }
            self?.viewModel.process(action: .renameTag(oldName: tag.name, newName: name, libraryId: libraryId))
        }
        controller.addTextField { textField in
            textField.text = tag.name
            textField.autocapitalizationType = .none
            textField.clearButtonMode = .whileEditing
            textField.addAction(UIAction { [weak textField, weak save] _ in
                let name = textField?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                save?.isEnabled = !name.isEmpty && name.count <= TagSplitterView.maxLength
            }, for: .editingChanged)
        }
        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        controller.addAction(save)
        controller.preferredAction = save
        present(controller, animated: true)
    }

    private func showDeletePrompt(for tag: Tag, libraryId: LibraryIdentifier) {
        let controller = UIAlertController(title: L10n.Tags.deleteTitle, message: L10n.Tags.deleteMessage, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.delete, style: .destructive) { [weak self] _ in
            self?.viewModel.process(action: .deleteTag(name: tag.name, libraryId: libraryId))
        })
        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        present(controller, animated: true)
    }

    /// Desktop's "Split…", which is also its fixer for tags too long to sync.
    private func showSplitter(for tag: Tag, libraryId: LibraryIdentifier) {
        let delimiter = TagSplitterView.pasteDelimiter(in: tag.name) ?? ";"
        let view = TagSplitterView(tag: tag.name, delimiter: delimiter, context: .libraryTag) { [weak self] result in
            guard let self else { return }
            dismiss(animated: true)
            switch result {
            case .tags(let names) where names.count == 1:
                viewModel.process(action: .renameTag(oldName: tag.name, newName: names[0], libraryId: libraryId))

            case .tags(let names):
                viewModel.process(action: .splitTag(name: tag.name, newNames: names, libraryId: libraryId))

            case .delete:
                viewModel.process(action: .deleteTag(name: tag.name, libraryId: libraryId))

            case nil:
                break
            }
        }
        presentTagEditingSheet(view)
    }
}

extension TagFilterViewController: DraggableViewController {
    func enablePanning() {
        collectionView.isScrollEnabled = true
    }

    func disablePanning() {
        collectionView.isScrollEnabled = false
    }
}

extension TagFilterViewController: UISearchBarDelegate {
    func searchBarShouldBeginEditing(_ searchBar: UISearchBar) -> Bool {
        searchBarScrollEnabled = false
        searchBarTopConstraint.constant = Self.searchBarTopOffset

        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut, animations: { [weak self] in
            guard let self else { return }
            collectionView.setContentOffset(CGPoint(), animated: false)
            view.layoutIfNeeded()
        })

        return true
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    func searchBarShouldEndEditing(_ searchBar: UISearchBar) -> Bool {
        searchBarScrollEnabled = context.scrollsSearchBarWithTags
        return true
    }
}

extension TagFilterViewController: ItemsTagFilterDelegate {
    func clearSelection() {
        viewModel.process(action: .deselectAllWithoutNotifying)
    }

    func itemsDidChange(filters: [ItemsFilter], collectionId: CollectionIdentifier, libraryId: LibraryIdentifier) {
        viewModel.process(action: .load(itemFilters: filters, collectionId: collectionId, libraryId: libraryId))
    }
}
