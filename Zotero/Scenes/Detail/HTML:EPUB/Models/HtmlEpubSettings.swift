//
//  HtmlEpubSettings.swift
//  Zotero
//
//  Created by Michal Rentka on 15.11.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct HtmlEpubSettings {
    /// Layout of PDF pages. Applies only to PDFs displayed by the reader.
    enum PdfScrollDirection: UInt {
        case vertical
        case horizontal
    }

    enum PdfPageMode: UInt {
        case single
        case double
    }

    enum PdfPageFitting: UInt {
        case width
        case page
        case automatic

        /// Name of the scale in PDF.js.
        var readerValue: String {
            switch self {
            case .width: return "page-width"
            case .page: return "page-fit"
            case .automatic: return "auto"
            }
        }
    }

    /// How an EPUB moves through its text. Applies only to EPUBs.
    enum EpubPageTransition: UInt {
        /// One page at a time.
        case jump
        /// The text scrolls vertically.
        case continuous

        /// Name of the flow mode in the reader.
        var readerValue: String {
            switch self {
            case .jump: return "paginated"
            case .continuous: return "scrolled"
            }
        }
    }

    var appearance: ReaderSettings.Appearance
    var epubPageTransition: EpubPageTransition = .jump
    var pdfScrollDirection: PdfScrollDirection = .vertical
    var pdfPageMode: PdfPageMode = .single
    /// With two pages side by side, whether the first page (usually a cover) stays alone.
    var pdfFirstPageSingle: Bool = true
    var pdfPageFitting: PdfPageFitting = .width
    /// Whether a finger draws with the ink tool like a pencil does. With it on, two fingers scroll while drawing; with it off only a pencil
    /// draws and one finger scrolls.
    var drawWithFinger: Bool = true

    /// Values of the scroll and spread modes in PDF.js.
    var pdfScrollMode: Int {
        return pdfScrollDirection == .horizontal ? 1 : 0
    }

    var pdfSpreadMode: Int {
        switch pdfPageMode {
        case .single: return 0
        case .double: return pdfFirstPageSingle ? 2 : 1
        }
    }

    static var `default`: HtmlEpubSettings {
        return HtmlEpubSettings(appearance: .automatic)
    }

    func createMenuSections(isPdf: Bool = false, isEpub: Bool = false, update: @escaping (HtmlEpubSettings) -> Void) -> [ReaderSettingsMenu.Section] {
        let appearanceSection = ReaderSettingsMenu.appearanceSection(selected: appearance, select: { value in apply({ $0.appearance = value }) })
        if isEpub {
            return [
                ReaderSettingsMenu.section(
                    title: L10n.Pdf.Settings.PageTransition.title,
                    imageName: "rectangle.portrait.on.rectangle.portrait.angled",
                    options: [
                        (L10n.Pdf.Settings.PageTransition.jump, EpubPageTransition.jump),
                        (L10n.Pdf.Settings.PageTransition.continuous, EpubPageTransition.continuous)
                    ],
                    selected: epubPageTransition,
                    select: { value in apply({ $0.epubPageTransition = value }) }
                ),
                appearanceSection
            ]
        }
        guard isPdf else { return [appearanceSection] }
        return [
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.PageMode.title,
                imageName: "rectangle.portrait.split.2x1",
                options: [(L10n.Pdf.Settings.PageMode.single, PdfPageMode.single), (L10n.Pdf.Settings.PageMode.double, PdfPageMode.double)],
                selected: pdfPageMode,
                select: { value in apply({ $0.pdfPageMode = value }) }
            ),
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.PageSpreads.title,
                imageName: "book",
                options: [(L10n.Pdf.Settings.PageSpreads.odd, false), (L10n.Pdf.Settings.PageSpreads.even, true)],
                selected: pdfFirstPageSingle,
                select: { value in apply({ $0.pdfFirstPageSingle = value }) }
            ),
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.ScrollDirection.title,
                imageName: "arrow.up.and.down.and.arrow.left.and.right",
                options: [
                    (L10n.Pdf.Settings.ScrollDirection.horizontal, PdfScrollDirection.horizontal),
                    (L10n.Pdf.Settings.ScrollDirection.vertical, PdfScrollDirection.vertical)
                ],
                selected: pdfScrollDirection,
                select: { value in apply({ $0.pdfScrollDirection = value }) }
            ),
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.PageFitting.title,
                imageName: "aspectratio",
                options: [
                    (L10n.Pdf.Settings.PageFitting.fit, PdfPageFitting.page),
                    (L10n.Pdf.Settings.PageFitting.fill, PdfPageFitting.width),
                    (L10n.Pdf.Settings.PageFitting.automatic, PdfPageFitting.automatic)
                ],
                selected: pdfPageFitting,
                select: { value in apply({ $0.pdfPageFitting = value }) }
            ),
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.DrawWithFinger.title,
                imageName: "hand.draw",
                options: [(L10n.Pdf.Settings.DrawWithFinger.on, true), (L10n.Pdf.Settings.DrawWithFinger.off, false)],
                selected: drawWithFinger,
                select: { value in apply({ $0.drawWithFinger = value }) }
            ),
            appearanceSection
        ]

        func apply(_ change: (inout HtmlEpubSettings) -> Void) {
            var settings = self
            change(&settings)
            update(settings)
        }
    }
}

extension HtmlEpubSettings: Codable {
    enum Keys: String, CodingKey {
        case appearance, pdfScrollDirection, pdfPageMode, pdfFirstPageSingle, pdfPageFitting, drawWithFinger, epubPageTransition
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let appearanceRaw = try container.decode(UInt.self, forKey: .appearance)
        appearance = ReaderSettings.Appearance(rawValue: appearanceRaw) ?? .automatic
        // Added later, so stored settings may lack them.
        pdfScrollDirection = (try? container.decode(UInt.self, forKey: .pdfScrollDirection)).flatMap({ PdfScrollDirection(rawValue: $0) }) ?? .vertical
        pdfPageMode = (try? container.decode(UInt.self, forKey: .pdfPageMode)).flatMap({ PdfPageMode(rawValue: $0) }) ?? .single
        pdfFirstPageSingle = (try? container.decode(Bool.self, forKey: .pdfFirstPageSingle)) ?? true
        pdfPageFitting = (try? container.decode(UInt.self, forKey: .pdfPageFitting)).flatMap({ PdfPageFitting(rawValue: $0) }) ?? .width
        drawWithFinger = (try? container.decode(Bool.self, forKey: .drawWithFinger)) ?? true
        epubPageTransition = (try? container.decode(UInt.self, forKey: .epubPageTransition)).flatMap({ EpubPageTransition(rawValue: $0) }) ?? .jump
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(appearance.rawValue, forKey: .appearance)
        try container.encode(pdfScrollDirection.rawValue, forKey: .pdfScrollDirection)
        try container.encode(pdfPageMode.rawValue, forKey: .pdfPageMode)
        try container.encode(pdfFirstPageSingle, forKey: .pdfFirstPageSingle)
        try container.encode(pdfPageFitting.rawValue, forKey: .pdfPageFitting)
        try container.encode(drawWithFinger, forKey: .drawWithFinger)
        try container.encode(epubPageTransition.rawValue, forKey: .epubPageTransition)
    }
}
