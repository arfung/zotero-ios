//
//  CitationComposerAction.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

enum CitationComposerAction {
    case preload(webView: WKWebView)
    case setTab(CitationComposerState.Tab)
    case search(String)
    case addSource(key: String)
    case removeSource(key: String)
    case moveSource(key: String, offset: Int)
    case setLabel(key: String, label: String)
    case setLocator(key: String, locator: String)
    case setPrefix(key: String, prefix: String)
    case setSuffix(key: String, suffix: String)
    case setOmitAuthor(key: String, omitAuthor: Bool)
    case showMoreOptions(key: String)
    case setKeepSorted(Bool)
    case setPreviewHeight(CGFloat)
    case toggleAnnotation(key: String)
    case copy
    case insert
    case cleanup
}
