//
//  CiteSearchViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 04.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

class CiteSearchViewController: UIViewController {
    @IBOutlet private weak var tableView: UITableView!
    @IBOutlet private weak var activityIndicator: UIActivityIndicatorView!

    private let viewModel: ViewModel<CiteSearchActionHandler>
    private let pickAction: (RemoteStyle) -> Void
    private let disposeBag: DisposeBag

    private var dataSource: UITableViewDiffableDataSource<Int, RemoteStyle>!
    weak var coordinatorDelegate: CitationStyleSearchSettingsCoordinatorDelegate?

    init(viewModel: ViewModel<CiteSearchActionHandler>, pickAction: @escaping (RemoteStyle) -> Void) {
        self.viewModel = viewModel
        self.pickAction = pickAction
        self.disposeBag = DisposeBag()
        super.init(nibName: "CiteSearchViewController", bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        self.setupTableView()
        self.setupSearchController()

        self.viewModel.stateObservable.subscribe(onNext: { [weak self] state in
            self?.update(state: state)
        }).disposed(by: self.disposeBag)

        self.viewModel.process(action: .load)
    }

    // MARK: - Actions

    private func update(state: CiteSearchState) {
        if state.error != nil {
            self.coordinatorDelegate?.showError(retryAction: { [weak self] in
                self?.viewModel.process(action: .load)
            }, cancelAction: { [weak self] in
                self?.navigationController?.popViewController(animated: true)
            })
        }

        if state.changes.contains(.loading) {
            self.activityIndicator.isHidden = !state.loading
            self.tableView.isHidden = state.loading

            if state.loading {
                self.activityIndicator.startAnimating()
            } else {
                self.activityIndicator.stopAnimating()
            }
        }

        if state.changes.contains(.preview), let styleId = state.updatedPreviewId {
            var snapshot = dataSource.snapshot()
            let styles = snapshot.itemIdentifiers.filter({ $0.id == styleId })
            if !styles.isEmpty {
                snapshot.reconfigureItems(styles)
                dataSource.apply(snapshot, animatingDifferences: false)
            }
        }

        if state.changes.contains(.styles) {
            let styles = state.filtered ?? state.styles

            var snapshot = NSDiffableDataSourceSnapshot<Int, RemoteStyle>()
            snapshot.appendSections([0])
            snapshot.appendItems(styles, toSection: 0)
            self.dataSource.apply(snapshot)
        }
    }

    // MARK: - Setups

    private func setupTableView() {
        self.tableView.delegate = self
        self.tableView.register(SubtitleCell.self, forCellReuseIdentifier: "Cell")

        self.dataSource = UITableViewDiffableDataSource(tableView: self.tableView, cellProvider: { [weak self] tableView, indexPath, style in
            let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
            cell.textLabel?.text = style.title
            cell.textLabel?.numberOfLines = 0
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.numberOfLines = 4
            if let preview = self?.viewModel.state.previews[style.id], !preview.isEmpty {
                cell.detailTextLabel?.text = preview
            } else {
                cell.detailTextLabel?.text = Formatter.sqlFormat.string(from: style.updated)
                // Load the preview after the table has finished asking for cells, since it reloads this cell.
                DispatchQueue.main.async {
                    self?.viewModel.process(action: .loadPreview(style))
                }
            }
            return cell
        })
    }

    private func setupSearchController() {
        let searchBar = UISearchBar()
        searchBar.placeholder = L10n.Settings.CiteSearch.searchTitle
        searchBar.rx.text.observe(on: MainScheduler.instance)
                         .debounce(.milliseconds(150), scheduler: MainScheduler.instance)
                         .subscribe(onNext: { [weak self] text in
                             self?.viewModel.process(action: .search(text ?? ""))
                         })
                         .disposed(by: self.disposeBag)
        self.navigationItem.titleView = searchBar
    }
}

extension CiteSearchViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        if let style = self.dataSource.itemIdentifier(for: indexPath) {
            self.pickAction(style)
            self.navigationController?.popViewController(animated: true)
        }
    }
}

/// A cell with the style's name and, under it, its sample citation from the style repository.
private final class SubtitleCell: UITableViewCell {
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: .subtitle, reuseIdentifier: reuseIdentifier)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
