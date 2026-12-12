//
//  WebpageSnapshotBrowserViewController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

import CocoaLumberjackSwift

/// Shows a webpage, so that the user can sign in, get past a check for robots or close pop-ups, and saves a snapshot of the page as it's shown.
/// Sign-ins are kept in the app's website data, so the site is still signed in the next time.
final class WebpageSnapshotBrowserViewController: UIViewController {
    private let url: URL
    private let saved: (WebpageSnapshotController.Snapshot) -> Void
    private let webView: WKWebView
    private let progressView: UIProgressView
    private let savingView: UIVisualEffectView
    private var saveItem: UIBarButtonItem?
    private var backItem: UIBarButtonItem?
    private var forwardItem: UIBarButtonItem?
    private var reloadItem: UIBarButtonItem?
    private var observations: [NSKeyValueObservation] = []
    private var saveTask: Task<Void, Never>?

    init(url: URL, saved: @escaping (WebpageSnapshotController.Snapshot) -> Void) {
        self.url = url
        self.saved = saved
        // The default website data store keeps sign-ins between snapshots.
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        progressView = UIProgressView(progressViewStyle: .bar)
        savingView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        saveTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupWebView()
        setupProgressView()
        setupSavingView()
        setupBarItems()
        observeWebView()
        webView.load(URLRequest(url: url))

        func setupWebView() {
            webView.uiDelegate = self
            webView.allowsBackForwardNavigationGestures = true
#if DEBUG
            webView.isInspectable = true
#endif
            webView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        }

        func setupProgressView() {
            progressView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(progressView)
            NSLayoutConstraint.activate([
                progressView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                progressView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                progressView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        }

        func setupSavingView() {
            let activityIndicator = UIActivityIndicatorView(style: .large)
            activityIndicator.startAnimating()
            let label = UILabel()
            label.text = L10n.ItemDetail.savingSnapshot
            label.font = .preferredFont(forTextStyle: .headline)
            label.adjustsFontForContentSizeCategory = true
            let stackView = UIStackView(arrangedSubviews: [activityIndicator, label])
            stackView.axis = .vertical
            stackView.spacing = 12
            stackView.alignment = .center
            stackView.translatesAutoresizingMaskIntoConstraints = false
            savingView.contentView.addSubview(stackView)
            savingView.layer.cornerRadius = 16
            savingView.clipsToBounds = true
            savingView.isHidden = true
            savingView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(savingView)
            NSLayoutConstraint.activate([
                stackView.topAnchor.constraint(equalTo: savingView.contentView.topAnchor, constant: 24),
                stackView.bottomAnchor.constraint(equalTo: savingView.contentView.bottomAnchor, constant: -24),
                stackView.leadingAnchor.constraint(equalTo: savingView.contentView.leadingAnchor, constant: 32),
                stackView.trailingAnchor.constraint(equalTo: savingView.contentView.trailingAnchor, constant: -32),
                savingView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                savingView.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
        }

        func setupBarItems() {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
                self?.cancel()
            })
            let saveItem = UIBarButtonItem(title: L10n.save, style: .done, target: nil, action: nil)
            saveItem.primaryAction = UIAction(title: L10n.save) { [weak self] _ in
                self?.save()
            }
            navigationItem.rightBarButtonItem = saveItem
            self.saveItem = saveItem

            let backItem = UIBarButtonItem(image: UIImage(systemName: "chevron.backward"), primaryAction: UIAction { [weak self] _ in
                self?.webView.goBack()
            })
            backItem.accessibilityLabel = L10n.back
            let forwardItem = UIBarButtonItem(image: UIImage(systemName: "chevron.forward"), primaryAction: UIAction { [weak self] _ in
                self?.webView.goForward()
            })
            forwardItem.accessibilityLabel = L10n.forward
            let reloadItem = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak self] _ in
                self?.webView.reload()
            })
            reloadItem.accessibilityLabel = L10n.ItemDetail.reloadPage
            toolbarItems = [backItem, forwardItem, .flexibleSpace(), reloadItem]
            self.backItem = backItem
            self.forwardItem = forwardItem
            self.reloadItem = reloadItem
        }

        func observeWebView() {
            observations = [
                webView.observe(\.url, options: [.initial, .new]) { [weak self] webView, _ in
                    self?.title = webView.url?.host(percentEncoded: false)
                },
                webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] webView, _ in
                    self?.backItem?.isEnabled = webView.canGoBack
                },
                webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] webView, _ in
                    self?.forwardItem?.isEnabled = webView.canGoForward
                },
                webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] webView, _ in
                    guard let self else { return }
                    progressView.setProgress(Float(webView.estimatedProgress), animated: webView.estimatedProgress > 0)
                    progressView.isHidden = webView.estimatedProgress >= 1
                }
            ]
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(false, animated: false)
    }

    private func cancel() {
        saveTask?.cancel()
        saveTask = nil
        dismiss(animated: true)
    }

    private func save() {
        guard saveTask == nil else { return }
        DDLogInfo("WebpageSnapshotBrowserViewController: save snapshot")
        set(isSaving: true)
        saveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await WebpageSnapshotController.capture(from: webView, webViewProvider: self)
                guard !Task.isCancelled else { return }
                saved(snapshot)
                dismiss(animated: true)
            } catch {
                guard !Task.isCancelled else { return }
                DDLogError("WebpageSnapshotBrowserViewController: could not save snapshot - \(error)")
                saveTask = nil
                set(isSaving: false)
                show(error: error)
            }
        }
    }

    private func set(isSaving: Bool) {
        savingView.isHidden = !isSaving
        webView.isUserInteractionEnabled = !isSaving
        navigationController?.isModalInPresentation = isSaving
        for item in [saveItem, backItem, forwardItem, reloadItem] {
            item?.isEnabled = !isSaving
        }
        if !isSaving {
            backItem?.isEnabled = webView.canGoBack
            forwardItem?.isEnabled = webView.canGoForward
        }
    }

    private func show(error: Error) {
        let message: String
        switch error as? WebpageSnapshotController.Error {
        case .notWebpage:
            message = L10n.Errors.ItemDetail.snapshotNotWebpage

        case .botCheck:
            message = L10n.Errors.ItemDetail.snapshotBotCheck

        case .blankPage:
            message = L10n.Errors.ItemDetail.snapshotBlankPage

        case .missingScript, .pageNotRead, .none:
            message = L10n.Errors.ItemDetail.snapshotFailed
        }
        let controller = UIAlertController(title: L10n.Errors.ItemDetail.cantSaveSnapshotTitle, message: message, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel))
        present(controller, animated: true)
    }
}

extension WebpageSnapshotBrowserViewController: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // Links and sign-ins that would open another window open here instead.
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

extension WebpageSnapshotBrowserViewController: WebViewProvider {
    /// Provides the hidden web view that the snapshot is made in.
    func addWebView(configuration: WKWebViewConfiguration?) -> WKWebView {
        let webView: WKWebView = configuration.flatMap({ WKWebView(frame: .zero, configuration: $0) }) ?? WKWebView()
        webView.isHidden = true
        view.insertSubview(webView, at: 0)
        return webView
    }
}
