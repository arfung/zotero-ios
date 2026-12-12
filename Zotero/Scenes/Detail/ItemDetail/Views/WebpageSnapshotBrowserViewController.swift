//
//  WebpageSnapshotBrowserViewController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

import CocoaLumberjackSwift

/// Shows an item's webpage, from which a snapshot of the page can be saved to the item. The user can sign in, get past a check for robots or
/// close pop-ups first, and the snapshot keeps the page as it's shown. Sign-ins are kept in the app's website data, so the site is still signed
/// in the next time.
final class WebpageSnapshotBrowserViewController: UIViewController {
    /// Text sizes to step through, as in Safari.
    private static let pageZooms: [CGFloat] = [0.5, 0.75, 0.85, 1, 1.15, 1.25, 1.5, 1.75, 2, 2.5, 3]

    private let url: URL
    /// Saves a snapshot to the item and returns its attachment.
    private let save: (WebpageSnapshotController.Snapshot) throws -> Attachment
    /// Opens a saved snapshot, once this screen has been dismissed.
    private let open: (Attachment, UIViewController) -> Void
    private let webView: WKWebView
    private let progressView: UIProgressView
    private let statusView: UIVisualEffectView
    private let statusActivityIndicator: UIActivityIndicatorView
    private let statusImageView: UIImageView
    private let statusLabel: UILabel
    private var saveItem: UIBarButtonItem?
    private var moreItem: UIBarButtonItem?
    private var backItem: UIBarButtonItem?
    private var forwardItem: UIBarButtonItem?
    private var shareItem: UIBarButtonItem?
    private var openInBrowserItem: UIBarButtonItem?
    private var reloadItem: UIBarButtonItem?
    private var observations: [NSKeyValueObservation] = []
    private var saveTask: Task<Void, Never>?
    /// The snapshot saved of the page shown, and the page's URL.
    private var saved: (attachment: Attachment, pageUrl: URL?)?
    private var contentMode: WKWebpagePreferences.ContentMode = .recommended
    private var effectiveContentMode: WKWebpagePreferences.ContentMode?

    private var pageUrl: URL {
        return webView.url ?? url
    }

    init(url: URL, save: @escaping (WebpageSnapshotController.Snapshot) throws -> Attachment, open: @escaping (Attachment, UIViewController) -> Void) {
        self.url = url
        self.save = save
        self.open = open
        // The default website data store keeps sign-ins between visits.
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        progressView = UIProgressView(progressViewStyle: .bar)
        statusView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        statusActivityIndicator = UIActivityIndicatorView(style: .large)
        statusImageView = UIImageView(image: UIImage(systemName: "checkmark.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 36)))
        statusLabel = UILabel()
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
        setupStatusView()
        setupBarItems()
        observeWebView()
        webView.load(URLRequest(url: url))

        func setupWebView() {
            webView.uiDelegate = self
            webView.navigationDelegate = self
            webView.allowsBackForwardNavigationGestures = true
            webView.isFindInteractionEnabled = true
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

        func setupStatusView() {
            statusActivityIndicator.startAnimating()
            statusImageView.tintColor = .label
            statusLabel.font = .preferredFont(forTextStyle: .headline)
            statusLabel.adjustsFontForContentSizeCategory = true
            let stackView = UIStackView(arrangedSubviews: [statusActivityIndicator, statusImageView, statusLabel])
            stackView.axis = .vertical
            stackView.spacing = 12
            stackView.alignment = .center
            stackView.translatesAutoresizingMaskIntoConstraints = false
            statusView.contentView.addSubview(stackView)
            statusView.layer.cornerRadius = 16
            statusView.clipsToBounds = true
            statusView.isHidden = true
            statusView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(statusView)
            NSLayoutConstraint.activate([
                stackView.topAnchor.constraint(equalTo: statusView.contentView.topAnchor, constant: 24),
                stackView.bottomAnchor.constraint(equalTo: statusView.contentView.bottomAnchor, constant: -24),
                stackView.leadingAnchor.constraint(equalTo: statusView.contentView.leadingAnchor, constant: 32),
                stackView.trailingAnchor.constraint(equalTo: statusView.contentView.trailingAnchor, constant: -32),
                statusView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                statusView.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
        }

        func setupBarItems() {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.close()
            })
            let saveItem = UIBarButtonItem(title: L10n.save, style: .done, target: nil, action: nil)
            let moreItem = UIBarButtonItem(
                image: UIImage(systemName: "ellipsis.circle"),
                menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.moreMenuElements() ?? [])
                }])
            )
            moreItem.accessibilityLabel = L10n.WebpageBrowser.more
            navigationItem.rightBarButtonItems = [saveItem, moreItem]
            self.saveItem = saveItem
            self.moreItem = moreItem
            updateSaveItem()

            let backItem = UIBarButtonItem(image: UIImage(systemName: "chevron.backward"), primaryAction: UIAction { [weak self] _ in
                self?.webView.goBack()
            })
            backItem.accessibilityLabel = L10n.back
            let forwardItem = UIBarButtonItem(image: UIImage(systemName: "chevron.forward"), primaryAction: UIAction { [weak self] _ in
                self?.webView.goForward()
            })
            forwardItem.accessibilityLabel = L10n.forward
            let shareItem = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), primaryAction: UIAction { [weak self] _ in
                self?.share()
            })
            shareItem.accessibilityLabel = L10n.share
            let openInBrowserItem = UIBarButtonItem(image: UIImage(systemName: "safari"), primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                UIApplication.shared.open(pageUrl)
            })
            openInBrowserItem.accessibilityLabel = L10n.WebpageBrowser.openInBrowser
            let reloadItem = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak self] _ in
                self?.webView.reload()
            })
            reloadItem.accessibilityLabel = L10n.WebpageBrowser.reload
            toolbarItems = [backItem, forwardItem, .flexibleSpace(), shareItem, .flexibleSpace(), openInBrowserItem, reloadItem]
            self.backItem = backItem
            self.forwardItem = forwardItem
            self.shareItem = shareItem
            self.openInBrowserItem = openInBrowserItem
            self.reloadItem = reloadItem
        }

        func observeWebView() {
            observations = [
                webView.observe(\.url, options: [.initial, .new]) { [weak self] webView, _ in
                    guard let self else { return }
                    title = webView.url?.host(percentEncoded: false)
                    // A snapshot saved of another page isn't of the page shown.
                    if let saved, saved.pageUrl != webView.url {
                        self.saved = nil
                        updateSaveItem()
                    }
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

    // MARK: - Actions

    private func close() {
        saveTask?.cancel()
        saveTask = nil
        dismiss(animated: true)
    }

    private func updateSaveItem() {
        guard let saveItem else { return }
        if let saved {
            saveItem.primaryAction = UIAction(title: L10n.WebpageBrowser.openSnapshot) { [weak self] _ in
                guard let self else { return }
                open(saved.attachment, self)
            }
        } else {
            saveItem.primaryAction = UIAction(title: L10n.save) { [weak self] _ in
                self?.saveSnapshot(andOpen: false)
            }
        }
        saveItem.style = .done
    }

    private func moreMenuElements() -> [UIMenuElement] {
        let isSaving = saveTask != nil
        var elements: [UIMenuElement] = []

        if saved == nil {
            let saveAndOpen = UIAction(title: L10n.WebpageBrowser.saveAndOpen, image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
                self?.saveSnapshot(andOpen: true)
            }
            if isSaving {
                saveAndOpen.attributes = .disabled
            }
            elements.append(UIMenu(options: .displayInline, children: [saveAndOpen]))
        }

        let copyLink = UIAction(title: L10n.WebpageBrowser.copyLink, image: UIImage(systemName: "link")) { [weak self] _ in
            guard let self else { return }
            UIPasteboard.general.url = pageUrl
        }
        let find = UIAction(title: L10n.WebpageBrowser.findOnPage, image: UIImage(systemName: "doc.text.magnifyingglass")) { [weak self] _ in
            self?.webView.findInteraction?.presentFindNavigator(showingReplace: false)
        }
        elements.append(UIMenu(options: .displayInline, children: [copyLink, find]))

        let zoom = webView.pageZoom
        let smaller = UIAction(title: L10n.WebpageBrowser.smallerText, image: UIImage(systemName: "textformat.size.smaller")) { [weak self] _ in
            self?.setPageZoom(Self.pageZooms.last(where: { $0 < zoom - 0.001 }))
        }
        let actualSize = UIAction(title: "\(Int((zoom * 100).rounded()))%") { [weak self] _ in
            self?.setPageZoom(1)
        }
        actualSize.accessibilityLabel = L10n.WebpageBrowser.actualSize
        let larger = UIAction(title: L10n.WebpageBrowser.largerText, image: UIImage(systemName: "textformat.size.larger")) { [weak self] _ in
            self?.setPageZoom(Self.pageZooms.first(where: { $0 > zoom + 0.001 }))
        }
        if zoom <= Self.pageZooms[0] + 0.001 {
            smaller.attributes = .disabled
        }
        if zoom >= Self.pageZooms[Self.pageZooms.count - 1] - 0.001 {
            larger.attributes = .disabled
        }
        let textSize = UIMenu(options: .displayInline, children: [smaller, actualSize, larger])
        textSize.preferredElementSize = .small
        elements.append(textSize)

        let showsDesktop = (effectiveContentMode ?? (traitCollection.horizontalSizeClass == .regular ? .desktop : .mobile)) == .desktop
        let contentModeAction = UIAction(
            title: showsDesktop ? L10n.WebpageBrowser.requestMobile : L10n.WebpageBrowser.requestDesktop,
            image: UIImage(systemName: showsDesktop ? "iphone" : "desktopcomputer")
        ) { [weak self] _ in
            self?.contentMode = showsDesktop ? .mobile : .desktop
            self?.webView.reload()
        }
        elements.append(UIMenu(options: .displayInline, children: [contentModeAction]))
        return elements
    }

    private func setPageZoom(_ zoom: CGFloat?) {
        guard let zoom else { return }
        webView.pageZoom = zoom
    }

    private func share() {
        let controller = UIActivityViewController(activityItems: [pageUrl], applicationActivities: nil)
        controller.popoverPresentationController?.sourceItem = shareItem
        present(controller, animated: true)
    }

    // MARK: - Saving

    private func saveSnapshot(andOpen: Bool) {
        guard saveTask == nil else { return }
        DDLogInfo("WebpageSnapshotBrowserViewController: save snapshot")
        set(isSaving: true)
        saveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await WebpageSnapshotController.capture(from: webView, webViewProvider: self)
                guard !Task.isCancelled else { return }
                let attachment = try save(snapshot)
                saveTask = nil
                set(isSaving: false)
                saved = (attachment, webView.url)
                updateSaveItem()
                if andOpen {
                    open(attachment, self)
                } else {
                    showSavedStatus()
                }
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
        if isSaving {
            showStatus(text: L10n.ItemDetail.savingSnapshot, isActivity: true)
        } else {
            statusView.isHidden = true
        }
        webView.isUserInteractionEnabled = !isSaving
        navigationController?.isModalInPresentation = isSaving
        for item in [saveItem, moreItem, shareItem, openInBrowserItem, reloadItem] {
            item?.isEnabled = !isSaving
        }
        backItem?.isEnabled = !isSaving && webView.canGoBack
        forwardItem?.isEnabled = !isSaving && webView.canGoForward
    }

    private func showStatus(text: String, isActivity: Bool) {
        statusLabel.text = text
        statusActivityIndicator.isHidden = !isActivity
        statusImageView.isHidden = isActivity
        statusView.alpha = 1
        statusView.isHidden = false
    }

    private func showSavedStatus() {
        showStatus(text: L10n.WebpageBrowser.saved, isActivity: false)
        UIAccessibility.post(notification: .announcement, argument: L10n.WebpageBrowser.saved)
        UIView.animate(withDuration: 0.3, delay: 1.2, options: []) { [weak self] in
            self?.statusView.alpha = 0
        } completion: { [weak self] _ in
            guard let self, saveTask == nil else { return }
            statusView.isHidden = true
            statusView.alpha = 1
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

extension WebpageSnapshotBrowserViewController: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        // Links to other apps, such as mail or phone numbers, open in those apps.
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(), !["http", "https", "about", "data", "blob", "file"].contains(scheme) {
            UIApplication.shared.open(url)
            decisionHandler(.cancel, preferences)
            return
        }
        preferences.preferredContentMode = contentMode
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        effectiveContentMode = navigation.effectiveContentMode
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        // Cancelled loads, and loads stopped to open a link in another app, aren't failures.
        guard !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled), !(error.domain == WKError.errorDomain && error.code == 102) else { return }
        DDLogError("WebpageSnapshotBrowserViewController: page didn't load - \(error)")
        let controller = UIAlertController(title: nil, message: error.localizedDescription, preferredStyle: .alert)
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
