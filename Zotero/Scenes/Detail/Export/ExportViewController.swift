//
//  ExportViewController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RxSwift

protocol ExportViewControllerDelegate: AnyObject {
    func share(file: URL?, text: String?, from button: UIBarButtonItem)
    func copied(text: String)
    func show(error: Error)
    func cancel()
}

/// Exports items to a file with an export translator, like desktop's File ▸ Export: pick a format and its options, then share the file.
final class ExportViewController: UIViewController {
    private enum Section {
        case format
        case options
    }

    private enum Row {
        case format
        case charset
        case option(ExportFormat.Option)
    }

    /// Text encodings offered for formats with a Character Set option, as in desktop's export dialog. "UTF-8xBOM" is UTF-8 with a byte order mark.
    private static let charsets = ["UTF-8", "UTF-8xBOM", "UTF-16", "ISO-8859-1", "windows-1252", "macintosh", "ISO-8859-2", "windows-1251", "Shift_JIS", "EUC-KR", "GBK", "Big5"]
    /// Options that need files on disk, which an export here can't write yet.
    private static let unsupportedOptionKeys: Set<String> = ["exportFileData", "includeAnnotations"]

    private let scope: ExportController.Scope
    private let baseName: String
    private unowned let exportController: ExportController
    private let disposeBag: DisposeBag

    private var formats: [ExportFormat] = []
    private var isExportingNotes = false
    private var selectedFormat: ExportFormat?
    /// Desktop's `export.translatorSettings`: the last value of each option, shared by all formats.
    private var settings: [String: Any] = [:]
    private var isExporting = false
    private var sections: [(Section, [Row])] = []

    private weak var tableView: UITableView!
    private weak var activityIndicator: UIActivityIndicatorView!
    private var shareButton: UIBarButtonItem!
    private var copyButton: UIBarButtonItem!
    weak var delegate: ExportViewControllerDelegate?

    /// - parameter baseName: Name of the exported file, without an extension, e.g. "Exported Items" or a collection's name.
    init(scope: ExportController.Scope, baseName: String, exportController: ExportController) {
        self.scope = scope
        self.baseName = baseName
        self.exportController = exportController
        disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        title = L10n.Export.title
        view.backgroundColor = .systemGroupedBackground
        setupNavigationBar()
        setupViews()
        loadFormats()
    }

    private func setupNavigationBar() {
        let cancel = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction(handler: { [weak self] _ in self?.delegate?.cancel() }))
        navigationItem.leftBarButtonItem = cancel

        shareButton = UIBarButtonItem(title: L10n.share, image: UIImage(systemName: "square.and.arrow.up"), primaryAction: UIAction(handler: { [weak self] _ in
            self?.export(share: true)
        }))
        copyButton = UIBarButtonItem(title: L10n.copy, image: UIImage(systemName: "doc.on.doc"), primaryAction: UIAction(handler: { [weak self] _ in
            self?.export(share: false)
        }))
        navigationItem.rightBarButtonItems = [shareButton, copyButton]
        shareButton.isEnabled = false
        copyButton.isEnabled = false
    }

    private func setupViews() {
        let tableView = UITableView(frame: .zero, style: .insetGrouped)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Cell")
        view.addSubview(tableView)

        let activityIndicator = UIActivityIndicatorView(style: .medium)
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        activityIndicator.hidesWhenStopped = true
        view.addSubview(activityIndicator)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        self.tableView = tableView
        self.activityIndicator = activityIndicator
    }

    // MARK: - Formats

    private func loadFormats() {
        activityIndicator.startAnimating()
        exportController.formats(for: scope)
            .subscribe(onSuccess: { [weak self] formats in
                self?.activityIndicator.stopAnimating()
                self?.set(formats: formats)
            }, onFailure: { [weak self] error in
                DDLogError("ExportViewController: can't load formats - \(error)")
                self?.activityIndicator.stopAnimating()
                self?.delegate?.show(error: error)
            })
            .disposed(by: disposeBag)
    }

    private func set(formats: [ExportFormat]) {
        self.formats = formats
        isExportingNotes = formats.contains(where: { $0.isNoteFormat })

        let lastId = isExportingNotes ? Defaults.shared.exportLastNoteTranslatorId : Defaults.shared.exportLastTranslatorId
        selectedFormat = formats.first(where: { $0.id == lastId }) ?? formats.first

        let savedSettings = isExportingNotes ? Defaults.shared.exportNoteTranslatorSettings : Defaults.shared.exportTranslatorSettings
        if let data = savedSettings.data(using: .utf8), let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            self.settings = settings
        }

        reload()
    }

    private func select(format: ExportFormat) {
        selectedFormat = format
        reload()
    }

    private func reload() {
        var sections: [(Section, [Row])] = []
        if let format = selectedFormat {
            var formatRows: [Row] = [.format]
            if format.charset != nil {
                formatRows.append(.charset)
            }
            sections.append((.format, formatRows))

            let options = format.options.filter({ !Self.unsupportedOptionKeys.contains($0.key) })
            if !options.isEmpty {
                sections.append((.options, options.map({ .option($0) })))
            }
        }
        self.sections = sections
        tableView.reloadData()
        updateButtons()
    }

    private func updateButtons() {
        let enabled = selectedFormat != nil && !isExporting
        shareButton.isEnabled = enabled
        copyButton.isEnabled = enabled
    }

    private var fileName: String? {
        guard let format = selectedFormat, !format.fileExtension.isEmpty else { return nil }
        return baseName + "." + format.fileExtension
    }

    private func value(for option: ExportFormat.Option) -> Bool {
        return (settings[option.key] as? Bool) ?? option.defaultValue
    }

    private func charset(for format: ExportFormat) -> String {
        if let charset = settings["exportCharset"] as? String, Self.charsets.contains(charset) {
            return charset
        }
        return format.charset ?? "UTF-8"
    }

    private static func title(forCharset charset: String) -> String {
        if charset == "UTF-8xBOM" {
            return L10n.Export.withBom(title(forCharset: "UTF-8"))
        }
        let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return charset }
        let name = String.localizedName(of: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
        return name.isEmpty ? charset : name
    }

    /// Display options for the translator, as desktop's export dialog passes them.
    private func displayOptions(for format: ExportFormat) -> [String: Any] {
        var options: [String: Any] = [:]
        for option in format.options {
            options[option.key] = Self.unsupportedOptionKeys.contains(option.key) ? false : value(for: option)
        }
        if format.charset != nil {
            options["exportCharset"] = charset(for: format)
        }
        return options
    }

    // MARK: - Export

    private func export(share: Bool) {
        guard let format = selectedFormat, !isExporting else { return }
        let options = displayOptions(for: format)
        saveSettings(format: format, options: options)

        isExporting = true
        updateButtons()
        activityIndicator.startAnimating()
        tableView.alpha = 0.5

        exportController.export(scope, format: format, options: options)
            .subscribe(onSuccess: { [weak self] text in
                guard let self else { return }
                finishExporting()
                if !share {
                    delegate?.copied(text: text)
                    return
                }
                guard let fileName else {
                    delegate?.share(file: nil, text: text, from: shareButton)
                    return
                }
                do {
                    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Export").appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let url = directory.appendingPathComponent(fileName.replacingOccurrences(of: "/", with: "-"))
                    try ExportController.data(from: text, charset: options["exportCharset"] as? String).write(to: url)
                    delegate?.share(file: url, text: nil, from: shareButton)
                } catch let error {
                    DDLogError("ExportViewController: can't write export - \(error)")
                    delegate?.show(error: error)
                }
            }, onFailure: { [weak self] error in
                DDLogError("ExportViewController: export failed - \(error)")
                self?.finishExporting()
                self?.delegate?.show(error: error)
            })
            .disposed(by: disposeBag)
    }

    private func finishExporting() {
        isExporting = false
        updateButtons()
        activityIndicator.stopAnimating()
        tableView.alpha = 1
    }

    private func saveSettings(format: ExportFormat, options: [String: Any]) {
        var settings = self.settings
        for (key, value) in options {
            settings[key] = value
        }
        let json = (try? JSONSerialization.data(withJSONObject: settings)).flatMap({ String(data: $0, encoding: .utf8) }) ?? ""
        if isExportingNotes {
            Defaults.shared.exportLastNoteTranslatorId = format.id
            Defaults.shared.exportNoteTranslatorSettings = json
        } else {
            Defaults.shared.exportLastTranslatorId = format.id
            Defaults.shared.exportTranslatorSettings = json
            var recent = Defaults.shared.recentExportTranslatorIds.filter({ $0 != format.id })
            recent.insert(format.id, at: 0)
            Defaults.shared.recentExportTranslatorIds = Array(recent.prefix(3))
        }
    }

    // MARK: - Menus

    private func formatMenu() -> UIMenu {
        let selectedId = selectedFormat?.id
        let action: (ExportFormat) -> UIAction = { format in
            UIAction(title: format.displayName, state: format.id == selectedId ? .on : .off) { [weak self] _ in
                self?.select(format: format)
            }
        }
        let recentIds = isExportingNotes ? [] : Defaults.shared.recentExportTranslatorIds
        let recent = recentIds.compactMap({ id in formats.first(where: { $0.id == id }) })
        guard !recent.isEmpty else {
            return UIMenu(children: formats.map(action))
        }
        return UIMenu(children: [
            UIMenu(title: L10n.Export.recent, options: .displayInline, children: recent.map(action)),
            UIMenu(title: L10n.Export.allFormats, options: .displayInline, children: formats.map(action))
        ])
    }

    private func charsetMenu(for format: ExportFormat) -> UIMenu {
        let selected = charset(for: format)
        return UIMenu(children: Self.charsets.map({ charset in
            UIAction(title: Self.title(forCharset: charset), state: charset == selected ? .on : .off) { [weak self] _ in
                self?.settings["exportCharset"] = charset
                self?.reload()
            }
        }))
    }

    private func menuButton(title: String, menu: UIMenu) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(scale: .small))
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 4
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 0)
        let button = UIButton(configuration: configuration)
        button.menu = menu
        button.showsMenuAsPrimaryAction = true
        button.accessibilityValue = title
        button.sizeToFit()
        return button
    }
}

extension ExportViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        return sections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return sections[section].1.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
        cell.selectionStyle = .none
        var content = cell.defaultContentConfiguration()

        switch sections[indexPath.section].1[indexPath.row] {
        case .format:
            content.text = L10n.Export.format
            let button = menuButton(title: selectedFormat?.displayName ?? "", menu: formatMenu())
            button.accessibilityLabel = L10n.Export.format
            cell.accessoryView = button

        case .charset:
            content.text = L10n.Export.characterSet
            if let format = selectedFormat {
                let button = menuButton(title: Self.title(forCharset: charset(for: format)), menu: charsetMenu(for: format))
                button.accessibilityLabel = L10n.Export.characterSet
                cell.accessoryView = button
            }

        case .option(let option):
            content.text = option.title
            let toggle = UISwitch()
            toggle.isOn = value(for: option)
            toggle.accessibilityLabel = option.title
            toggle.addAction(UIAction(handler: { [weak self, weak toggle] _ in
                guard let toggle else { return }
                self?.settings[option.key] = toggle.isOn
            }), for: .valueChanged)
            cell.accessoryView = toggle
        }

        cell.contentConfiguration = content
        return cell
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == sections.count - 1, let fileName else { return nil }
        return L10n.Export.footer(fileName)
    }
}
