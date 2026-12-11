//
//  CitationSearchResultsViewController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

/// Items the composer's search field found, or suggests before anything is typed.
final class CitationSearchResultsViewController: UITableViewController {
    private static let cellId = "Cell"

    var results: [CitationComposerState.SearchResult] = [] {
        didSet {
            tableView.reloadData()
        }
    }
    var isSearching = false
    var selected: ((String) -> Void)?

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.cellId)
        tableView.keyboardDismissMode = .onDrag
        tableView.backgroundColor = .systemGroupedBackground
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        return 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return results.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard !results.isEmpty else { return nil }
        return isSearching ? L10n.Citation.Composer.results : L10n.Citation.Composer.suggestions
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        return results.isEmpty && isSearching ? L10n.Citation.Composer.noResults : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellId, for: indexPath)
        let result = results[indexPath.row]
        var configuration = UIListContentConfiguration.subtitleCell()
        configuration.text = result.title
        configuration.secondaryText = result.subtitle
        configuration.secondaryTextProperties.color = .secondaryLabel
        configuration.textProperties.numberOfLines = 2
        cell.contentConfiguration = configuration
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        selected?(results[indexPath.row].key)
    }
}
