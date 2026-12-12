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
    /// Actions shown in the navigation bar when there's room for them, otherwise in the More menu.
    private enum BarAction: CaseIterable {
        case back, forward, reload, share, copyLink, find, textSize, contentMode, openInBrowser

        /// Actions in the order they keep their place in the bar as it narrows: the last moves to the More menu first.
        static let priority: [BarAction] = [.back, .forward, .reload, .share, .openInBrowser, .find, .textSize, .copyLink, .contentMode]
        /// Actions that keep their place even if the page's host then doesn't fit in the bar.
        static let essential: [BarAction] = [.back, .forward]
        /// Actions shown as icons before the title, after closing, in visual order.
        static let leadingIcons: [BarAction] = [.back, .forward, .reload]
        /// Actions shown as icons after the title, in visual order. The More button follows them.
        static let trailingIcons: [BarAction] = [.share, .copyLink, .find, .textSize, .contentMode]
    }

    /// Estimated sizes of the navigation bar's contents, a little generous so that what's shown isn't squeezed. The bar puts neighbouring
    /// icons in one group and each text button in a group of its own.
    private enum BarMetrics {
        static let margin: CGFloat = 16
        static let spacing: CGFloat = 12
        static let iconWidth: CGFloat = 52
        static let groupPadding: CGFloat = 4
        static let textPadding: CGFloat = 40
        /// Room for the page's host, shortened if need be. With less, the bar doesn't show it.
        static let minTitleWidth: CGFloat = 120
        /// Width of the navigation bar beside the status bar, where they share a row, as on the outer screen of iPhone Duo.
        static let widthBesideStatusBar: CGFloat = 270
    }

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
    private var closeItem: UIBarButtonItem?
    private var saveItem: UIBarButtonItem?
    private var moreItem: UIBarButtonItem?
    private var barItems: [BarAction: UIBarButtonItem] = [:]
    /// Actions shown in the navigation bar, `nil` before the bar is first laid out. The others are in the More menu.
    private var shownActions: Set<BarAction>?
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
            // The page scrolls under the navigation bar, which shows it through its glass and blurs it at the edge. The page starts below
            // the bar, as the web view insets its content by the safe area.
            setContentScrollView(webView.scrollView, for: .top)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: view.topAnchor),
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
            closeItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.close()
            })
            saveItem = UIBarButtonItem(title: L10n.save, style: .done, target: nil, action: nil)
            updateSaveItem()
            let moreItem = UIBarButtonItem(
                image: UIImage(systemName: "ellipsis"),
                menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.moreMenuElements() ?? [])
                }])
            )
            moreItem.accessibilityLabel = L10n.WebpageBrowser.more
            self.moreItem = moreItem

            for action in BarAction.allCases {
                let item: UIBarButtonItem
                switch action {
                case .openInBrowser:
                    // Opening the page in the browser is common enough to name; the More menu says where it opens.
                    item = UIBarButtonItem(primaryAction: UIAction(title: L10n.WebpageBrowser.open) { [weak self] _ in
                        self?.openInBrowser()
                    })

                case .textSize:
                    item = UIBarButtonItem(
                        image: UIImage(systemName: "textformat.size"),
                        menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                            completion(self.flatMap({ [$0.textSizeMenu()] }) ?? [])
                        }])
                    )

                case .back, .forward, .reload, .share, .copyLink, .find, .contentMode:
                    let barAction = menuAction(for: action)
                    item = UIBarButtonItem(image: barAction.image, primaryAction: barAction)
                    item.title = nil
                }
                item.accessibilityLabel = title(for: action)
                barItems[action] = item
            }
            updateContentModeItem()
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
                    guard let self else { return }
                    barItems[.back]?.isEnabled = webView.canGoBack && saveTask == nil
                },
                webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] webView, _ in
                    guard let self else { return }
                    barItems[.forward]?.isEnabled = webView.canGoForward && saveTask == nil
                },
                webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] webView, _ in
                    guard let self else { return }
                    progressView.setProgress(Float(webView.estimatedProgress), animated: webView.estimatedProgress > 0)
                    progressView.isHidden = webView.estimatedProgress >= 1
                }
            ]
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateNavigationItems()
    }

    // MARK: - Navigation bar

    /// Shows as many actions in the navigation bar as fit beside closing, saving and the page's host, in order of priority, and the rest in
    /// the More menu. Going back and forward stay in the bar in place of the host where there isn't room for both. Only plain bar buttons
    /// are used: with a custom view in a bar that's too narrow, the system collapses every button.
    private func updateNavigationItems() {
        guard let closeItem, let saveItem, let moreItem, view.window != nil else { return }
        let availableWidth = navigationBarWidth
        var shown = Set(BarAction.allCases)
        for action in BarAction.priority.reversed() where !BarAction.essential.contains(action) && width(showing: shown, withTitle: true) > availableWidth {
            shown.remove(action)
        }
        for action in BarAction.essential.reversed() where width(showing: shown, withTitle: false) > availableWidth {
            shown.remove(action)
        }
        guard shown != shownActions else { return }
        shownActions = shown

        let items: ([BarAction]) -> [UIBarButtonItem] = { [weak self] actions in
            actions.filter(shown.contains).compactMap({ self?.barItems[$0] })
        }
        navigationItem.leftBarButtonItems = [closeItem] + items(BarAction.leadingIcons)
        // The first item is the rightmost.
        var rightItems = [saveItem] + items([.openInBrowser])
        if shown.count < BarAction.allCases.count {
            rightItems.append(moreItem)
        }
        navigationItem.rightBarButtonItems = rightItems + items(BarAction.trailingIcons).reversed()
    }

    /// Width the navigation bar's buttons and title can take, without the window's controls in its corner, or beside the status bar where
    /// they share a row.
    private var navigationBarWidth: CGFloat {
        var width = view.bounds.width
        if #available(iOS 26.0, *) {
            let insets = view.edgeInsets(for: .safeArea(cornerAdaptation: .horizontal))
            width -= insets.left + insets.right
        }
        if isNavigationBarSharingRowWithStatusBar {
            width = min(width, BarMetrics.widthBesideStatusBar)
        }
        return width
    }

    /// Estimated width of the navigation bar with the given actions shown, and room for the page's host if asked.
    private func width(showing shown: Set<BarAction>, withTitle: Bool) -> CGFloat {
        func iconGroupWidth(count: Int) -> CGFloat {
            return CGFloat(count) * BarMetrics.iconWidth + BarMetrics.groupPadding
        }

        func textWidth(_ text: String?, weight: UIFont.Weight) -> CGFloat {
            let font = UIFont.systemFont(ofSize: UIFont.labelFontSize, weight: weight)
            return ceil(((text ?? "") as NSString).size(withAttributes: [.font: font]).width) + BarMetrics.textPadding
        }

        var groups = [iconGroupWidth(count: 1)]
        let leadingCount = BarAction.leadingIcons.filter(shown.contains).count
        if leadingCount > 0 {
            groups.append(iconGroupWidth(count: leadingCount))
        }
        let iconCount = BarAction.trailingIcons.filter(shown.contains).count + (shown.count < BarAction.allCases.count ? 1 : 0)
        if iconCount > 0 {
            groups.append(iconGroupWidth(count: iconCount))
        }
        if shown.contains(.openInBrowser) {
            groups.append(textWidth(L10n.WebpageBrowser.open, weight: .regular))
        }
        groups.append(textWidth(saveItem?.title, weight: .semibold))
        // The title sits between the groups, so there's a space on each side of it.
        return 2 * BarMetrics.margin + groups.reduce(0, +) + CGFloat(groups.count) * BarMetrics.spacing + (withTitle ? BarMetrics.minTitleWidth : 0)
    }

    private func title(for action: BarAction) -> String {
        switch action {
        case .back:
            return L10n.back

        case .forward:
            return L10n.forward

        case .reload:
            return L10n.WebpageBrowser.reload

        case .share:
            return L10n.share

        case .copyLink:
            return L10n.WebpageBrowser.copyLink

        case .find:
            return L10n.WebpageBrowser.findOnPage

        case .textSize:
            return L10n.WebpageBrowser.textSize

        case .contentMode:
            return showsDesktopWebsite ? L10n.WebpageBrowser.requestMobile : L10n.WebpageBrowser.requestDesktop

        case .openInBrowser:
            return L10n.WebpageBrowser.openInBrowser
        }
    }

    /// The action as a menu item, also the bar button's action for an icon. Text size is a menu of its own, see `textSizeMenu()`.
    private func menuAction(for action: BarAction) -> UIAction {
        let imageName: String
        let handler: () -> Void
        switch action {
        case .back:
            imageName = "chevron.backward"
            handler = { [weak self] in self?.webView.goBack() }

        case .forward:
            imageName = "chevron.forward"
            handler = { [weak self] in self?.webView.goForward() }

        case .reload:
            imageName = "arrow.clockwise"
            handler = { [weak self] in self?.webView.reload() }

        case .share:
            imageName = "square.and.arrow.up"
            handler = { [weak self] in self?.share() }

        case .copyLink:
            imageName = "link"
            handler = { [weak self] in
                guard let self else { return }
                UIPasteboard.general.url = pageUrl
            }

        case .find:
            imageName = "doc.text.magnifyingglass"
            handler = { [weak self] in self?.webView.findInteraction?.presentFindNavigator(showingReplace: false) }

        case .textSize:
            imageName = "textformat.size"
            handler = {}

        case .contentMode:
            imageName = showsDesktopWebsite ? "iphone" : "desktopcomputer"
            handler = { [weak self] in self?.toggleContentMode() }

        case .openInBrowser:
            imageName = "safari"
            handler = { [weak self] in self?.openInBrowser() }
        }
        return UIAction(title: title(for: action), image: UIImage(systemName: imageName)) { _ in handler() }
    }

    /// The actions that aren't in the navigation bar.
    private func moreMenuElements() -> [UIMenuElement] {
        let hidden = Set(BarAction.allCases).subtracting(shownActions ?? [])
        func actions(_ actions: [BarAction]) -> [UIAction] {
            return actions.filter(hidden.contains).map { action in
                let barAction = self.menuAction(for: action)
                if (action == .back && !self.webView.canGoBack) || (action == .forward && !self.webView.canGoForward) {
                    barAction.attributes = .disabled
                }
                return barAction
            }
        }
        var elements: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: actions([.back, .forward, .reload])),
            UIMenu(options: .displayInline, children: actions([.openInBrowser, .share, .copyLink, .find]))
        ]
        if hidden.contains(.textSize) {
            elements.append(textSizeMenu())
        }
        elements.append(UIMenu(options: .displayInline, children: actions([.contentMode])))
        return elements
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
                self?.saveSnapshot()
            }
        }
        saveItem.style = .done
        // The button's title changes its width.
        updateNavigationItems()
    }

    /// Smaller text, the current size (which goes back to actual size) and larger text, in one row.
    private func textSizeMenu() -> UIMenu {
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
        let menu = UIMenu(options: .displayInline, children: [smaller, actualSize, larger])
        menu.preferredElementSize = .small
        return menu
    }

    /// Whether the page is shown as on a computer rather than on a phone.
    private var showsDesktopWebsite: Bool {
        return (effectiveContentMode ?? (traitCollection.horizontalSizeClass == .regular ? .desktop : .mobile)) == .desktop
    }

    private func updateContentModeItem() {
        let action = menuAction(for: .contentMode)
        barItems[.contentMode]?.image = action.image
        barItems[.contentMode]?.accessibilityLabel = action.title
    }

    private func toggleContentMode() {
        contentMode = showsDesktopWebsite ? .mobile : .desktop
        webView.reload()
    }

    private func setPageZoom(_ zoom: CGFloat?) {
        guard let zoom else { return }
        webView.pageZoom = zoom
    }

    private func openInBrowser() {
        UIApplication.shared.open(pageUrl)
    }

    private func share() {
        let controller = UIActivityViewController(activityItems: [pageUrl], applicationActivities: nil)
        controller.popoverPresentationController?.sourceItem = (shownActions?.contains(.share) == true ? barItems[.share] : nil) ?? moreItem
        present(controller, animated: true)
    }

    // MARK: - Saving

    private func saveSnapshot() {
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
                showSavedStatus()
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
        for item in [saveItem, moreItem] + Array(barItems.values) {
            item?.isEnabled = !isSaving
        }
        barItems[.back]?.isEnabled = !isSaving && webView.canGoBack
        barItems[.forward]?.isEnabled = !isSaving && webView.canGoForward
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
        updateContentModeItem()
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
