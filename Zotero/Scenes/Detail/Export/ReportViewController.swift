//
//  ReportViewController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

import CocoaLumberjackSwift

/// Shows desktop's item report (Generate Report from Items/Collection), with Share (HTML or PDF) and Print.
final class ReportViewController: UIViewController {
    private let scope: ReportGenerator.Scope
    private let generator: ReportGenerator
    /// Name of shared files and print jobs, e.g. "Zotero Report" or a collection's name.
    private let name: String
    private var html: String?
    private var temporaryFiles: [URL] = []

    private weak var webView: WKWebView!
    private weak var activityIndicator: UIActivityIndicatorView!
    private var shareButton: UIBarButtonItem!

    /// Presents the report of `scope` as a sheet.
    /// - parameter name: Name of the collection the report is for, if any.
    static func present(from presenter: UIViewController, scope: ReportGenerator.Scope, name: String?, controllers: Controllers) {
        guard let dbStorage = controllers.userControllers?.dbStorage else { return }
        let generator = ReportGenerator(dbStorage: dbStorage, schemaController: controllers.schemaController)
        let controller = ReportViewController(scope: scope, name: name ?? L10n.Report.title, generator: generator)
        let navigationController = UINavigationController(rootViewController: controller)
        navigationController.modalPresentationStyle = .pageSheet
        navigationController.sheetPresentationController?.detents = [.large()]
        presenter.present(navigationController, animated: true)
    }

    init(scope: ReportGenerator.Scope, name: String, generator: ReportGenerator) {
        self.scope = scope
        self.name = name
        self.generator = generator
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for url in temporaryFiles {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = L10n.Report.title
        view.backgroundColor = .systemBackground
        setupViews()
        setupNavigationBar()
        load()
    }

    override var keyCommands: [UIKeyCommand]? {
        return [UIKeyCommand(title: L10n.Citation.print, action: #selector(printReport), input: "p", modifierFlags: .command)]
    }

    // MARK: - Setup

    private func setupViews() {
        let configuration = WKWebViewConfiguration()
        // Like desktop's report viewer, the report runs no scripts.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        view.addSubview(webView)
        self.webView = webView

        let activityIndicator = UIActivityIndicatorView(style: .medium)
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        activityIndicator.hidesWhenStopped = true
        view.addSubview(activityIndicator)
        self.activityIndicator = activityIndicator

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func setupNavigationBar() {
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.leftBarButtonItem = done

        let shareHTML = UIAction(title: L10n.Citation.Share.html, image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { [weak self] _ in
            self?.shareHTML()
        }
        let sharePDF = UIAction(title: L10n.Citation.Share.pdf, image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
            self?.sharePDF()
        }
        let print = UIAction(title: L10n.Citation.print, image: UIImage(systemName: "printer")) { [weak self] _ in
            self?.printReport()
        }
        let menu = UIMenu(children: [UIMenu(options: .displayInline, children: [shareHTML, sharePDF]), print])
        shareButton = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), menu: menu)
        shareButton.accessibilityLabel = L10n.share
        shareButton.isEnabled = false
        navigationItem.rightBarButtonItem = shareButton
    }

    // MARK: - Report

    private func load() {
        activityIndicator.startAnimating()
        generator.report(for: scope) { [weak self] result in
            guard let self else { return }
            activityIndicator.stopAnimating()
            switch result {
            case .success(let html):
                self.html = html
                webView.loadHTMLString(html, baseURL: nil)
                shareButton.isEnabled = true

            case .failure(let error):
                let message = (error as? ReportGenerator.Error) == .noItems ? L10n.Report.noItems : L10n.Report.failed
                let controller = UIAlertController(title: L10n.error, message: message, preferredStyle: .alert)
                controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel) { [weak self] _ in
                    self?.dismiss(animated: true)
                })
                present(controller, animated: true)
            }
        }
    }

    private func shareHTML() {
        guard let html else { return }
        do {
            let url = try temporaryURL(ext: "html")
            try Data(html.utf8).write(to: url)
            share(url)
        } catch let error {
            DDLogError("ReportViewController: can't write HTML - \(error)")
        }
    }

    private func sharePDF() {
        do {
            let url = try PDFRenderer.write(formatter: webView.viewPrintFormatter(), name: name)
            temporaryFiles.append(url)
            share(url)
        } catch let error {
            DDLogError("ReportViewController: can't create PDF - \(error)")
        }
    }

    @objc private func printReport() {
        guard shareButton.isEnabled else { return }
        let printInfo = UIPrintInfo(dictionary: nil)
        printInfo.outputType = .general
        printInfo.jobName = name

        let controller = UIPrintInteractionController.shared
        controller.printInfo = printInfo
        controller.printFormatter = webView.viewPrintFormatter()
        controller.present(from: shareButton, animated: true) { _, _, error in
            if let error {
                DDLogError("ReportViewController: can't print - \(error)")
            }
        }
    }

    private func share(_ url: URL) {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.popoverPresentationController?.sourceItem = shareButton
        present(controller, animated: true)
    }

    private func temporaryURL(ext: String) throws -> URL {
        let url = try CitationBibliographyExportActionHandler.temporaryURL(for: name, ext: ext)
        temporaryFiles.append(url)
        return url
    }
}

extension ReportViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Links in the report (URLs, DOIs) open in the browser.
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased()) {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
    }
}
