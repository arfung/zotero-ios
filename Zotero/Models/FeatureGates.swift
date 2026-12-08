//
//  FeatureGates.swift
//  Zotero
//
//  Created by Michal Rentka on 10.03.2025.
//  Copyright © 2025 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct FeatureGates: OptionSet {
    typealias RawValue = Int16

    let rawValue: Int16

    static let multipleOpenItems = FeatureGates(rawValue: 1 << 0)
    static let documentWorker = FeatureGates(rawValue: 1 << 1)
    static let downloadFilesAtSync = FeatureGates(rawValue: 1 << 2)
    static let speech = FeatureGates(rawValue: 1 << 3)
    static let documentWorkerDebugging = FeatureGates(rawValue: 1 << 4)
    static let readingMode = FeatureGates(rawValue: 1 << 5)
    /// Opens PDFs in the web reader (PDF.js), the same reader which displays snapshots and EPUBs, instead of the native PDF reader.
    static let pdfjsReader = FeatureGates(rawValue: 1 << 6)
    /// Opens PDFs in an experimental reader built on Apple's PDFKit. Takes precedence over `pdfjsReader`, which it also turns on, because
    /// everything else that handles PDFs (export, previews, reading mode) then takes the paths which don't use the native PDF reader's SDK.
    static let pdfkitReader = FeatureGates(rawValue: 1 << 7)

    static var enabled: FeatureGates {
        var gates: FeatureGates = []

#if FEATURE_GATE_ALL
        gates.insert(.multipleOpenItems)
        gates.insert(.documentWorker)
        gates.insert(.downloadFilesAtSync)
        gates.insert(.speech)
        gates.insert(.documentWorkerDebugging)
        gates.insert(.readingMode)
        gates.insert(.pdfjsReader)
#else
#if FEATURE_GATE_DOCUMENT_WORKER
        gates.insert(.documentWorker)
#endif

#if FEATURE_GATE_MULTIPLE_OPEN_ITEMS
        gates.insert(.multipleOpenItems)
#endif

#if FEATURE_GATE_DOWNLOAD_FILES_AT_SYNC
        gates.insert(.downloadFilesAtSync)
#endif

#if FEATURE_GATE_SPEECH
        gates.insert(.speech)
        gates.insert(.documentWorker)
#endif

#if FEATURE_GATE_DOCUMENT_WORKER_DEBUGGING
        gates.insert(.documentWorkerDebugging)
        gates.insert(.documentWorker)
#endif

#if FEATURE_GATE_READING_MODE
        gates.insert(.readingMode)
        // Reading mode renders the structured document text, which the document worker extracts.
        gates.insert(.documentWorker)
#endif

#if FEATURE_GATE_PDFJS_READER
        gates.insert(.pdfjsReader)
#endif

#if FEATURE_GATE_PDFKIT_READER
        gates.insert(.pdfkitReader)
        gates.insert(.pdfjsReader)
#endif
#endif

        return gates
    }
}
