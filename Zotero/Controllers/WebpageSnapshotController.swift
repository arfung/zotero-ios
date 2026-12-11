//
//  WebpageSnapshotController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

import CocoaLumberjackSwift
import RxSwift

/// Creates snapshots of webpages from their URLs, the way the share extension does for a page shared from Safari: the page is loaded in a hidden
/// web view, the share extension's preprocessing script (`ExtensionScript.js`) reads it, and SingleFile saves it as one HTML file
/// (`SnapshotWebViewHandler`).
final class WebpageSnapshotController {
    enum Error: Swift.Error {
        case webViewNotProvided
        case missingScript
        /// The URL leads to a file, such as a PDF, rather than to a webpage.
        case notWebpage
        case pageNotRead
        /// The site showed a bot check instead of the page.
        case botCheck
        /// The page has nothing to show without its own scripts, which are off in the snapshot.
        case blankPage
    }

    struct Snapshot {
        let html: String
        /// The page's URL, after redirects.
        let url: URL
    }

    /// How long to wait for the page to load.
    private static let loadTimeout: RxTimeInterval = .seconds(20)
    /// Size to lay out the page at if the window's size isn't known.
    private static let defaultViewportSize = CGSize(width: 390, height: 844)

    weak var webViewProvider: WebViewProvider?

    @MainActor
    func capture(url: URL) async throws -> Snapshot {
        guard let webViewProvider else { throw Error.webViewNotProvided }
        guard let scriptUrl = Bundle.main.url(forResource: "ExtensionScript", withExtension: "js"), let script = try? String(contentsOf: scriptUrl, encoding: .utf8) else {
            throw Error.missingScript
        }

        let webView = webViewProvider.addWebView(configuration: nil)
        defer {
            webView.stopLoading()
            webView.removeFromSuperview()
        }
        // The page is laid out at the size of the window, as in a browser, since that decides which of its elements are shown.
        webView.frame = CGRect(origin: .zero, size: webView.window?.bounds.size ?? Self.defaultViewportSize)
        let loader = WebViewHandler(webView: webView, javascriptHandlers: nil)

        DDLogInfo("WebpageSnapshotController: load page")
        try await result(of: loader.load(webUrl: url, timeout: Self.loadTimeout))
        let data = try await result(of: loader.run(preprocessingScript: script))
        guard let page = data as? [String: Any], page["hasDocument"] as? Bool == true else { throw Error.pageNotRead }
        if let contentType = page["contentType"] as? String, !contentType.hasPrefix("text/html"), !contentType.hasPrefix("application/xhtml") {
            throw Error.notWebpage
        }
        guard let html = page["html"] as? String else { throw Error.pageNotRead }
        if WebpageSnapshot.isBotCheck(html: html) {
            throw Error.botCheck
        }
        let snapshotPage = WebpageSnapshot.Page(scriptData: page)
        let pageUrl = (page["url"] as? String).flatMap({ URL(string: $0) }) ?? url

        let handler = SnapshotWebViewHandler(
            webViewProvider: webViewProvider,
            viewportSize: snapshotPage.viewportSize ?? webView.frame.size,
            cookies: page["cookies"] as? String,
            userAgent: page["userAgent"] as? String,
            referrer: page["referrer"] as? String
        )
        defer {
            handler.tearDown()
        }
        DDLogInfo("WebpageSnapshotController: capture snapshot")
        do {
            let result = try await handler.capture(html: snapshotPage.html ?? html, url: pageUrl, removesOverlays: Defaults.shared.shareExtensionSnapshotRemovesOverlays)
            DDLogInfo("WebpageSnapshotController: captured snapshot - \(result.html.utf8.count) bytes, \(result.requests) requests (\(result.failedRequests) failed)")
            return Snapshot(html: result.html, url: pageUrl)
        } catch SnapshotWebViewHandler.Error.botCheck {
            throw Error.botCheck
        } catch SnapshotWebViewHandler.Error.blankPage {
            throw Error.blankPage
        }
    }

    /// Waits for `single`, subscribed on the main thread, since web views may only be used there. (RxSwift's `value` subscribes on the thread
    /// it happens to run on.)
    @MainActor
    private func result<T>(of single: Single<T>) async throws -> T {
        return try await withCheckedThrowingContinuation { continuation in
            _ = single.subscribe(onSuccess: { continuation.resume(returning: $0) }, onFailure: { continuation.resume(throwing: $0) })
        }
    }
}
