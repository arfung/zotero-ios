//
//  PDFDocumentExporter.swift
//  Zotero
//
//  Created by Michal Rentka on 25.01.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

import CocoaLumberjackSwift
import PSPDFKit

struct PDFDocumentExporter {
    enum Error: Swift.Error {
        case filenameMissing
        case fileError(Swift.Error)
        case pdfError(Swift.Error)
    }

    static func export(annotations: [PSPDFKit.Annotation], key: String, libraryId: LibraryIdentifier, url: URL,
                       fileStorage: FileStorage, dbStorage: DbStorage, completed: @escaping (Result<File, Error>) -> Void) {
        // Load proper filename for pdf
        guard let filename = try? dbStorage.perform(request: ReadFilenameDbRequest(libraryId: libraryId, key: key), on: .main) else {
            completed(.failure(.filenameMissing))
            return
        }

        let toFile = Files.pdfToShare(filename: filename, key: key)

        // Remove file if it exists
        try? fileStorage.remove(toFile)

        do {
            // Create a copy of current pdf
            let fromFile = Files.file(from: url)
            try fileStorage.copy(from: fromFile, to: toFile)
        } catch let error {
            completed(.failure(.fileError(error)))
            return
        }

        // Create a PSPDFKit document and import all zotero annotations
        let document = Document(url: toFile.createUrl())
        document.add(annotations: annotations, options: nil)

        document.save { result in
            inMainThread {
                switch result {
                case .success: completed(.success(toFile))
                case .failure(let error): completed(.failure(.pdfError(error)))
                }
            }
        }
    }
}

/// Runs actions of the bundled document worker, the PDF worker of the desktop app, on a PDF. The worker lives in a web view which isn't displayed.
final class PDFWorkerSession: NSObject {
    enum Error: Swift.Error {
        case workerMissing
        case invalidResult
        case closed
        case timedOut
    }

    private static let hostPage = """
    <!DOCTYPE html>
    <html><head><meta charset="UTF-8"></head><body><script>
    let worker = new Worker('worker.js');
    let lastId = 0;
    let waiting = {};

    // The worker failed to load or threw, it won't answer the actions waiting for it.
    worker.onerror = function (e) {
      let error = new Error(e.message || 'worker failed');
      for (let id of Object.keys(waiting)) {
        let promise = waiting[id];
        delete waiting[id];
        promise.reject(error);
      }
    };

    worker.onmessage = async function (e) {
      let message = e.data;
      if (message.responseID) {
        let promise = waiting[message.responseID];
        if (!promise) return;
        delete waiting[message.responseID];
        if (message.error) {
          promise.reject(new Error(message.error.message || message.error.name || 'worker action failed'));
        }
        else {
          promise.resolve(message.data);
        }
        return;
      }
      // The worker asks for the fonts, character maps and decoders it needs.
      if (message.id && message.action === 'FetchData') {
        try {
          let data = new Uint8Array(await (await fetch(message.data)).arrayBuffer());
          worker.postMessage({ responseID: message.id, data }, [data.buffer]);
        }
        catch (error) {
          worker.postMessage({ responseID: message.id, error: { name: String(error) } });
        }
      }
    };

    // Returns the buffer the action produced as a base64 string, or null if it produced none.
    async function run(action, parameters) {
      let buf = await (await fetch('input.pdf')).arrayBuffer();
      let data = Object.assign({ buf }, parameters);
      for (let key of Object.keys(data)) {
        if (data[key] === null) delete data[key];
      }
      let result = await new Promise(function (resolve, reject) {
        let id = ++lastId;
        waiting[id] = { resolve, reject };
        worker.postMessage({ id, action, data }, [buf]);
      });
      if (!result || !result.buf) return null;
      let bytes = new Uint8Array(result.buf);
      let binary = '';
      for (let offset = 0; offset < bytes.length; offset += 0x8000) {
        binary += String.fromCharCode.apply(null, bytes.subarray(offset, offset + 0x8000));
      }
      return btoa(binary);
    }
    </script></body></html>
    """

    private let directory: File
    private let webView: WKWebView
    /// Time after which an action fails if the worker didn't answer, so that a worker which never answers doesn't keep it waiting forever.
    private let timeout: TimeInterval
    private var isLoaded = false
    private var isClosed = false
    private var pending: [() -> Void] = []
    private var completions: [UUID: (Result<String?, Swift.Error>) -> Void] = [:]

    /// - parameter url: The PDF the worker works with. It's copied, so later changes of the file aren't seen.
    init(url: URL) throws {
        // The page of the worker can only read files of its own directory, so the worker and the document are copied to a temporary one.
        guard let bundledWorker = Bundle.main.url(forResource: "document_worker", withExtension: nil, subdirectory: "Bundled") else { throw Error.workerMissing }
        let directory = Files.temporaryDirectory
        let directoryUrl = directory.createUrl()
        do {
            try FileManager.default.createDirectory(at: directoryUrl, withIntermediateDirectories: true)
            for name in ["worker.js", "standard_fonts", "cmaps", "wasm"] {
                try FileManager.default.copyItem(at: bundledWorker.appendingPathComponent(name), to: directoryUrl.appendingPathComponent(name))
            }
            try FileManager.default.copyItem(at: url, to: directoryUrl.appendingPathComponent("input.pdf"))
            try Self.hostPage.write(to: directoryUrl.appendingPathComponent("worker.html"), atomically: true, encoding: .utf8)
        } catch let error {
            try? FileManager.default.removeItem(at: directoryUrl)
            throw error
        }
        self.directory = directory
        // Large documents take longer to process, so the timeout grows with the size of the document (1 s per MB).
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue ?? 0
        timeout = 120 + size / 1_000_000

        let configuration = WKWebViewConfiguration()
        configuration.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.loadFileURL(directoryUrl.appendingPathComponent("worker.html"), allowingReadAccessTo: directoryUrl)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory.createUrl())
    }

    /// Runs an action of the worker. Has to be called on the main thread, where the completion is called too.
    /// - parameter completion: Called with the buffer the action produced, encoded as base64, or `nil` if it produced none.
    func run(action: String, parameters: [String: Any], completion: @escaping (Result<String?, Swift.Error>) -> Void) {
        guard !isClosed else {
            completion(.failure(Error.closed))
            return
        }
        let id = UUID()
        completions[id] = completion
        let work = { [weak self] in
            guard let self, completions[id] != nil else { return }
            webView.callAsyncJavaScript("return await run(action, parameters);", arguments: ["action": action, "parameters": parameters], in: nil, in: .page) { [weak self] result in
                guard let self, let completion = completions.removeValue(forKey: id) else { return }
                switch result {
                case .success(let value):
                    if value is NSNull {
                        completion(.success(nil))
                    } else if let base64 = value as? String {
                        completion(.success(base64))
                    } else {
                        completion(.failure(Error.invalidResult))
                    }

                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
        if isLoaded {
            work()
        } else {
            pending.append(work)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, let completion = completions.removeValue(forKey: id) else { return }
            DDLogError("PDFWorkerSession: \(action) timed out")
            completion(.failure(Error.timedOut))
        }
    }

    /// Stops the worker. Actions which haven't finished fail.
    func close() {
        fail(with: Error.closed)
    }

    private func fail(with error: Swift.Error) {
        guard !isClosed else { return }
        isClosed = true
        webView.navigationDelegate = nil
        webView.stopLoading()
        pending = []
        let completions = self.completions
        self.completions = [:]
        completions.values.forEach({ $0(.failure(error)) })
    }
}

extension PDFWorkerSession: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        let pending = self.pending
        self.pending = []
        pending.forEach({ $0() })
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Swift.Error) {
        fail(with: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Swift.Error) {
        fail(with: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        fail(with: WebViewHandler.Error.webContentProcessTerminated)
    }
}

/// Exports a PDF with annotations written into the file by the document worker, the same way the desktop app does it.
final class PDFWorkerDocumentExporter {
    private let fileStorage: FileStorage
    private let dbStorage: DbStorage
    private var session: PDFWorkerSession?

    init(fileStorage: FileStorage, dbStorage: DbStorage) {
        self.fileStorage = fileStorage
        self.dbStorage = dbStorage
    }

    /// - parameter annotations: Annotations in the format of the document worker: `id`, `type`, `authorName`, `comment`, `color`, `position`, `dateModified` and `tags`.
    func export(
        annotations: [[String: Any]],
        password: String?,
        key: String,
        libraryId: LibraryIdentifier,
        url: URL,
        completed: @escaping (Result<File, PDFDocumentExporter.Error>) -> Void
    ) {
        session?.close()
        session = nil

        guard let filename = try? dbStorage.perform(request: ReadFilenameDbRequest(libraryId: libraryId, key: key), on: .main) else {
            completed(.failure(.filenameMissing))
            return
        }
        let toFile = Files.pdfToShare(filename: filename, key: key)

        do {
            if fileStorage.has(toFile) {
                try fileStorage.remove(toFile)
            }
            guard !annotations.isEmpty else {
                try fileStorage.copy(from: url.path, to: toFile)
                completed(.success(toFile))
                return
            }

            let session = try PDFWorkerSession(url: url)
            self.session = session
            session.run(action: "pdf.writeAnnotations", parameters: ["annotations": annotations, "password": password ?? NSNull()]) { [weak self] result in
                guard let self else { return }
                self.session = nil
                switch result {
                case .success(let base64):
                    guard let data = base64.flatMap({ Data(base64Encoded: $0) }) else {
                        completed(.failure(.pdfError(PDFWorkerSession.Error.invalidResult)))
                        return
                    }
                    do {
                        try fileStorage.write(data, to: toFile, options: .atomic)
                        completed(.success(toFile))
                    } catch let error {
                        completed(.failure(.fileError(error)))
                    }

                case .failure(let error):
                    DDLogError("PDFWorkerDocumentExporter: worker failed - \(error)")
                    completed(.failure(.pdfError(error)))
                }
            }
        } catch let error {
            DDLogError("PDFWorkerDocumentExporter: can't prepare export - \(error)")
            completed(.failure(.fileError(error)))
        }
    }
}
