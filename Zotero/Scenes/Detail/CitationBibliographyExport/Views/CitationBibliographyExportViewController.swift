//
//  CitationBibliographyExportViewController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

import CocoaLumberjackSwift
import RxSwift

/// Creates a bibliography or citations: the rendered result is the body of the sheet, and changes as the style, language or mode change.
/// The result is copied, shared as a file (RTF, HTML, PDF) or as text, or printed.
final class CitationBibliographyExportViewController: UIViewController {
    private let viewModel: ViewModel<CitationBibliographyExportActionHandler>
    private let disposeBag: DisposeBag

    private weak var modeControl: UISegmentedControl!
    private weak var styleButton: UIButton!
    private weak var languageButton: UIButton!
    private weak var webView: WKWebView!
    private weak var activityIndicator: UIActivityIndicatorView!
    private weak var errorLabel: UILabel!
    private var copyButton: UIBarButtonItem!
    private var shareButton: UIBarButtonItem!

    weak var coordinatorDelegate: CitationBibliographyExportCoordinatorDelegate?

    init(viewModel: ViewModel<CitationBibliographyExportActionHandler>) {
        self.viewModel = viewModel
        disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var keyCommands: [UIKeyCommand]? {
        return [UIKeyCommand(title: L10n.Citation.print, action: #selector(printOutput(_:)), input: "p", modifierFlags: .command)]
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        title = L10n.Citation.createBibliography
        view.backgroundColor = .systemBackground
        setupNavigationBar()
        setupViews()
        updateOptions(for: viewModel.state)
        updatePreview(for: viewModel.state)

        viewModel.stateObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                self?.update(to: state)
            })
            .disposed(by: disposeBag)

        viewModel.process(action: .render)
    }

    // MARK: - State

    private func update(to state: CitationBibliographyExportState) {
        if state.changes.contains(.options) {
            updateOptions(for: state)
        }
        if state.changes.contains(.preview) {
            updatePreview(for: state)
        }
        if state.changes.contains(.copied) {
            coordinatorDelegate?.copied(mode: state.mode)
        }
        if state.changes.contains(.output), let output = state.output {
            coordinatorDelegate?.share(output: output, from: shareButton)
        }
    }

    private func updateOptions(for state: CitationBibliographyExportState) {
        modeControl.setTitle(state.style.isNoteStyle ? L10n.Citation.notes : L10n.Citation.citations, forSegmentAt: 1)
        modeControl.selectedSegmentIndex = state.mode == .bibliography ? 0 : 1

        var styleConfiguration = styleButton.configuration
        styleConfiguration?.title = state.style.title
        styleButton.configuration = styleConfiguration
        styleButton.accessibilityValue = state.style.title
        styleButton.menu = styleMenu(for: state)

        var languageConfiguration = languageButton.configuration
        languageConfiguration?.title = state.localeName
        languageButton.configuration = languageConfiguration
        languageButton.accessibilityValue = state.localeName
        languageButton.isEnabled = state.languagePickerEnabled
    }

    private func updatePreview(for state: CitationBibliographyExportState) {
        let hasPreview = state.preview != nil && state.error == nil
        copyButton.isEnabled = hasPreview && !state.isLoading
        shareButton.isEnabled = hasPreview && !state.isLoading

        if state.isLoading {
            activityIndicator.startAnimating()
        } else {
            activityIndicator.stopAnimating()
        }
        // An older preview stays visible, dimmed, while the new one is rendered
        webView.alpha = state.isLoading ? 0.35 : 1

        if let error = state.error {
            errorLabel.text = message(for: error, mode: state.mode)
            errorLabel.isHidden = false
            webView.isHidden = true
            return
        }
        errorLabel.isHidden = true
        webView.isHidden = false

        guard !state.isLoading, let preview = state.preview else { return }
        webView.loadHTMLString(Self.document(with: preview), baseURL: nil)
    }

    private func message(for error: Error, mode: CitationBibliographyExportState.OutputMode) -> String {
        if let error = error as? CitationController.Error, error == .invalidItemTypes {
            return L10n.Errors.Citation.invalidTypes
        }
        switch mode {
        case .bibliography:
            return L10n.Errors.Citation.generateBibliography

        case .citation:
            return L10n.Errors.Citation.generateCitation
        }
    }

    /// The preview as a page. It follows the system's text size and appearance on screen; printed (and as PDF) it's black on white in a
    /// serif font, like a document.
    private static func document(with fragment: String) -> String {
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root { color-scheme: light dark; }
        body { font: -apple-system-body; margin: 16px 20px 32px; overflow-wrap: break-word; background: transparent; }
        a { color: inherit; }
        @media print {
            :root { color-scheme: light; }
            body { font: 12pt "Times New Roman", Times, serif; margin: 0; color: #000; }
            a { text-decoration: none; }
        }
        </style></head>
        <body>\(fragment)</body></html>
        """
    }

    // MARK: - Actions

    @objc private func modeChanged() {
        viewModel.process(action: .setMode(modeControl.selectedSegmentIndex == 0 ? .bibliography : .citation))
    }

    @objc private func close() {
        coordinatorDelegate?.cancel()
    }

    @objc private func copyOutput() {
        viewModel.process(action: .copy)
    }

    @objc private func printOutput(_ sender: Any?) {
        guard shareButton.isEnabled else { return }
        coordinatorDelegate?.print(formatter: webView.viewPrintFormatter(), jobName: viewModel.state.fileName, from: shareButton)
    }

    private func sharePDF() {
        do {
            let url = try PDFRenderer.write(formatter: webView.viewPrintFormatter(), name: viewModel.state.fileName)
            coordinatorDelegate?.share(output: .file(url), from: shareButton)
        } catch let error {
            DDLogError("CitationBibliographyExportViewController: can't create PDF - \(error)")
        }
    }

    private func styleMenu(for state: CitationBibliographyExportState) -> UIMenu {
        let recent = state.recentStyles.map { style in
            UIAction(title: style.title, state: style.identifier == state.style.identifier ? .on : .off) { [weak self] _ in
                guard let self, style.identifier != viewModel.state.style.identifier else { return }
                viewModel.process(action: .setStyle(style))
            }
        }
        let more = UIAction(title: L10n.Citation.moreStyles, image: UIImage(systemName: "ellipsis.circle")) { [weak self] _ in
            self?.coordinatorDelegate?.showStylePicker(picked: { style in
                self?.viewModel.process(action: .setStyle(style))
            })
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: recent), more])
    }

    private func shareMenu() -> UIMenu {
        let formats = UIMenu(title: L10n.Citation.Share.title, options: .displayInline, children: [
            UIAction(title: L10n.Citation.Share.rtf, image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
                self?.viewModel.process(action: .share(.rtf))
            },
            UIAction(title: L10n.Citation.Share.pdf, image: UIImage(systemName: "doc")) { [weak self] _ in
                self?.sharePDF()
            },
            UIAction(title: L10n.Citation.Share.html, image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { [weak self] _ in
                self?.viewModel.process(action: .share(.html))
            },
            UIAction(title: L10n.Citation.Share.text, image: UIImage(systemName: "text.alignleft")) { [weak self] _ in
                self?.viewModel.process(action: .share(.text))
            }
        ])
        let print = UIAction(title: L10n.Citation.print, image: UIImage(systemName: "printer")) { [weak self] _ in
            self?.printOutput(nil)
        }
        return UIMenu(children: [formats, UIMenu(options: .displayInline, children: [print])])
    }

    // MARK: - Setups

    private func setupNavigationBar() {
        let close = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        navigationItem.leftBarButtonItem = close

        let copy: UIBarButtonItem
        if #available(iOS 26.0.0, *) {
            copy = UIBarButtonItem(title: L10n.copy, style: .prominent, target: self, action: #selector(copyOutput))
        } else {
            copy = UIBarButtonItem(title: L10n.copy, style: .done, target: self, action: #selector(copyOutput))
        }
        copyButton = copy

        let share = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), menu: shareMenu())
        share.accessibilityLabel = L10n.share
        shareButton = share

        navigationItem.rightBarButtonItems = [copy, share]
    }

    private func setupViews() {
        let modeControl = UISegmentedControl(items: [L10n.Citation.bibliography, L10n.Citation.citations])
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        self.modeControl = modeControl

        let styleButton = optionButton(accessibilityLabel: L10n.Citation.style)
        styleButton.showsMenuAsPrimaryAction = true
        styleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.styleButton = styleButton

        let languageButton = optionButton(accessibilityLabel: L10n.Citation.language)
        languageButton.setContentHuggingPriority(.required, for: .horizontal)
        languageButton.addAction(UIAction { [weak self] _ in
            self?.coordinatorDelegate?.showLanguagePicker(picked: { locale in
                self?.viewModel.process(action: .setLocale(id: locale.id, name: locale.name))
            })
        }, for: .primaryActionTriggered)
        self.languageButton = languageButton

        let optionsStack = UIStackView(arrangedSubviews: [styleButton, languageButton])
        optionsStack.axis = .horizontal
        optionsStack.spacing = 8
        optionsStack.alignment = .center

        let headerStack = UIStackView(arrangedSubviews: [modeControl, optionsStack])
        headerStack.axis = .vertical
        headerStack.spacing = 12
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerStack)

        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(separator)

        let configuration = WKWebViewConfiguration()
        configuration.dataDetectorTypes = []
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        self.webView = webView

        let activityIndicator = UIActivityIndicatorView(style: .medium)
        activityIndicator.hidesWhenStopped = true
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(activityIndicator)
        self.activityIndicator = activityIndicator

        let errorLabel = UILabel()
        errorLabel.font = .preferredFont(forTextStyle: .body)
        errorLabel.adjustsFontForContentSizeCategory = true
        errorLabel.textColor = .secondaryLabel
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(errorLabel)
        self.errorLabel = errorLabel

        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            headerStack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            separator.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 12),
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)),
            webView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            activityIndicator.centerXAnchor.constraint(equalTo: webView.centerXAnchor),
            activityIndicator.topAnchor.constraint(equalTo: webView.topAnchor, constant: 32),
            errorLabel.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            errorLabel.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            errorLabel.topAnchor.constraint(equalTo: webView.topAnchor, constant: 32)
        ])
    }

    /// A pop-up style button showing the value of an option.
    private func optionButton(accessibilityLabel: String) -> UIButton {
        var configuration = UIButton.Configuration.gray()
        configuration.cornerStyle = .capsule
        configuration.image = UIImage(systemName: "chevron.up.chevron.down")
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small)
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 6
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = accessibilityLabel
        return button
    }
}

extension CitationBibliographyExportViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Only the preview itself is shown; links in it (URLs, DOIs) aren't followed inside the sheet.
        decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
    }
}

/// Renders a print formatter to a paginated PDF on the paper size of the user's region, with 1 in margins.
private final class PDFRenderer: UIPrintPageRenderer {
    private let paper: CGRect

    private init(paperSize: CGSize) {
        paper = CGRect(origin: .zero, size: paperSize)
        super.init()
    }

    override var paperRect: CGRect {
        return paper
    }

    override var printableRect: CGRect {
        return paper.insetBy(dx: 72, dy: 72)
    }

    static func write(formatter: UIPrintFormatter, name: String) throws -> URL {
        let usesLetter = Locale.current.measurementSystem == .us
        let renderer = PDFRenderer(paperSize: usesLetter ? CGSize(width: 612, height: 792) : CGSize(width: 595.28, height: 841.89))
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)

        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, renderer.paper, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for page in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: page, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()

        let url = try CitationBibliographyExportActionHandler.temporaryURL(for: name, ext: "pdf")
        try (data as Data).write(to: url)
        return url
    }
}
