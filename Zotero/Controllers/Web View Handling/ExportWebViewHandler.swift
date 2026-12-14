//
//  ExportWebViewHandler.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation
import WebKit

import CocoaLumberjackSwift
import RxSwift

/// Runs export translators (BibTeX, RIS, Zotero RDF…) in a hidden web view with the translation framework, as desktop's
/// `Zotero.Translate.Export` does. See `translation/export.js`.
final class ExportWebViewHandler: WebViewHandler {
    /// Handlers for communication with JS in `webView`
    enum JSHandlers: String, CaseIterable {
        /// Reports the result of an export: `{id, string}` or `{id, error}`.
        case export = "exportHandler"
        /// Handler used to log JS debug info.
        case log = "logHandler"
    }

    enum Error: Swift.Error {
        case cantFindFile
        case deinitialized
        case exportFailed(String)
    }

    private unowned let translatorsController: TranslatorsAndStylesController
    private var responseHandlers: [String: (SingleEvent<String>) -> Void] = [:]

    init(webView: WKWebView, translatorsController: TranslatorsAndStylesController) {
        self.translatorsController = translatorsController
        super.init(webView: webView, javascriptHandlers: JSHandlers.allCases.map({ $0.rawValue }))

        receivedMessageHandler = { [weak self] name, body in
            self?.receiveMessage(name: name, body: body)
        }
    }

    override func initializeWebView() -> Single<()> {
        DDLogInfo("ExportWebViewHandler: initialize web view")
        return loadIndex()
            .flatMap { _ -> Single<(String, String)> in
                return loadBundledFiles()
            }
            .flatMap { encodedSchema, encodedDateFormats -> Single<Any> in
                return self.call(javascript: "initSchemaAndDateFormats(\(encodedSchema), \(encodedDateFormats));")
            }
            .flatMap { _ -> Single<[RawTranslator]> in
                return self.translatorsController.translators(types: .export)
            }
            // Translators come on a background queue when they were being updated, and the web view must only be used on the main thread.
            .observe(on: MainScheduler.instance)
            .flatMap { translators -> Single<Any> in
                DDLogInfo("ExportWebViewHandler: init \(translators.count) translators")
                var encodedTranslators = ""
                autoreleasepool {
                    encodedTranslators = WebViewEncoder.encodeAsJSONForJavascript(translators)
                }
                return self.call(javascript: "initTranslators(\(encodedTranslators));")
            }
            .map { _ in () }

        func loadIndex() -> Single<()> {
            guard let indexUrl = Bundle.main.url(forResource: "export", withExtension: "html", subdirectory: "translation") else {
                return .error(Error.cantFindFile)
            }
            return load(fileUrl: indexUrl)
        }

        func loadBundledFiles() -> Single<(String, String)> {
            guard let schemaUrl = Bundle.main.url(forResource: "schema", withExtension: "json", subdirectory: "Bundled"),
                  let schemaData = try? Data(contentsOf: schemaUrl),
                  let dateFormatsUrl = Bundle.main.url(forResource: "dateFormats", withExtension: "json", subdirectory: "translation/translate/modules/utilities/resource"),
                  let dateFormatsData = try? Data(contentsOf: dateFormatsUrl)
            else {
                DDLogError("ExportWebViewHandler: can't load schema or date formats")
                return .error(Error.cantFindFile)
            }
            return .just((WebViewEncoder.encodeForJavascript(schemaData), WebViewEncoder.encodeForJavascript(dateFormatsData)))
        }
    }

    /// Exports `payload` with the translator `translatorId`.
    /// - parameter payload: `{items, collections, libraryID}`, as `translation/export.js` expects it.
    /// - parameter options: Display options for the translator, or nil for its defaults.
    /// - returns: The translator's output.
    func export(payload: [String: Any], translatorId: String, options: [String: Any]?) -> Single<String> {
        return performAfterInitialization()
            .flatMap { [weak self] _ -> Single<String> in
                guard let self else { return .error(Error.deinitialized) }
                return .create { [weak self] subscriber -> Disposable in
                    guard let self else {
                        subscriber(.failure(Error.deinitialized))
                        return Disposables.create()
                    }
                    let id = UUID().uuidString
                    responseHandlers[id] = subscriber

                    let encodedPayload = WebViewEncoder.encodeAsJSONForJavascript(payload)
                    let encodedOptions = options.flatMap({ WebViewEncoder.encodeAsJSONForJavascript($0) }) ?? "''"
                    let encodedTranslatorId = WebViewEncoder.encodeAsInlineJSONForJavascript([translatorId])
                    let javascript = "exportItems('\(id)', \(encodedPayload), \(encodedTranslatorId)[0], \(encodedOptions));"
                    let disposable = call(javascript: javascript)
                        .subscribe(on: MainScheduler.instance)
                        .observe(on: MainScheduler.instance)
                        .subscribe(onFailure: { [weak self] error in
                            DDLogError("ExportWebViewHandler: javascript call failed - \(error)")
                            self?.finish(id: id, with: .failure(error))
                        })

                    return Disposables.create { [weak self] in
                        self?.responseHandlers[id] = nil
                        disposable.dispose()
                    }
                }
            }
    }

    private func finish(id: String, with event: SingleEvent<String>) {
        guard let handler = responseHandlers.removeValue(forKey: id) else { return }
        handler(event)
    }

    /// Communication with JS in `webView`.
    private func receiveMessage(name: String, body: Any) {
        guard let handler = JSHandlers(rawValue: name) else { return }

        switch handler {
        case .export:
            guard let body = body as? [String: Any], let id = body["id"] as? String else {
                DDLogError("ExportWebViewHandler: unexpected export response - \(body)")
                return
            }
            if let string = body["string"] as? String {
                finish(id: id, with: .success(string))
            } else {
                let message = (body["error"] as? String) ?? "unknown error"
                DDLogError("ExportWebViewHandler: export failed - \(message)")
                finish(id: id, with: .failure(Error.exportFailed(message)))
            }

        case .log:
            DDLogInfo("ExportWebViewHandler: JSLOG - \(body)")
        }
    }
}
