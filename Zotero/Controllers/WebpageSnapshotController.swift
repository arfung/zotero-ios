//
//  WebpageSnapshotController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import WebKit

import CocoaLumberjackSwift

/// Creates a snapshot of the page open in a web view, the way the share extension does for a page shared from Safari: the share extension's
/// preprocessing script (`ExtensionScript.js`) reads the page, and SingleFile saves it as one HTML file (`SnapshotWebViewHandler`).
enum WebpageSnapshotController {
    enum Error: Swift.Error {
        case missingScript
        /// The page is a file, such as a PDF, rather than a webpage.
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

    /// - parameter webView: Web view with the page, as the user sees it.
    /// - parameter webViewProvider: Provides the hidden web view that SingleFile runs in.
    @MainActor
    static func capture(from webView: WKWebView, webViewProvider: WebViewProvider) async throws -> Snapshot {
        guard let scriptUrl = Bundle.main.url(forResource: "ExtensionScript", withExtension: "js"), let script = try? String(contentsOf: scriptUrl, encoding: .utf8) else {
            throw Error.missingScript
        }

        let data = try await webView.callAsyncJavaScript(script + "\n" + WebViewHandler.awaitPreprocessingResult, arguments: [:], in: nil, contentWorld: .page)
        guard let page = data as? [String: Any], page["hasDocument"] as? Bool == true else { throw Error.pageNotRead }
        if let contentType = page["contentType"] as? String, !contentType.hasPrefix("text/html"), !contentType.hasPrefix("application/xhtml") {
            throw Error.notWebpage
        }
        guard let html = page["html"] as? String, let pageUrl = (page["url"] as? String).flatMap({ URL(string: $0) }) ?? webView.url else { throw Error.pageNotRead }
        if WebpageSnapshot.isBotCheck(html: html) {
            throw Error.botCheck
        }
        let snapshotPage = WebpageSnapshot.Page(scriptData: page)

        let handler = SnapshotWebViewHandler(
            webViewProvider: webViewProvider,
            viewportSize: snapshotPage.viewportSize ?? webView.bounds.size,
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

    /// Writes a snapshot to its attachment file and returns its attachment. Like a PDF added to an item, the file is named after the item.
    static func attachment(for snapshot: Snapshot, parentTitle: String, libraryId: LibraryIdentifier, fileStorage: FileStorage) throws -> Attachment {
        let key = KeyGenerator.newKey
        let name = parentTitle.isEmpty ? (snapshot.url.host ?? L10n.Shareext.snapshotTitle) : String(parentTitle.prefix(100))
        let filename = FilenameFormatter.validate(filename: name) + "." + WebpageSnapshot.fileExtension
        let file = Files.attachmentFile(in: libraryId, key: key, filename: filename, contentType: WebpageSnapshot.mimeType)
        try fileStorage.write(Data(snapshot.html.utf8), to: file, options: .atomic)
        return Attachment(
            type: .file(filename: filename, contentType: WebpageSnapshot.mimeType, location: .local, linkType: .importedUrl, compressed: false),
            title: L10n.Shareext.snapshotTitle,
            url: snapshot.url.absoluteString,
            key: key,
            libraryId: libraryId
        )
    }
}
