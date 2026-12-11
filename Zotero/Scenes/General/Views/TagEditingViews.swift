//
//  TagEditingViews.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import SwiftUI
import UIKit

/// Desktop's tag splitter and long tag fixer (`longTagFixer.xhtml`): splits a tag at a character, and for a tag too long to sync, also edits or
/// deletes it.
struct TagSplitterView: View {
    enum Context: Equatable {
        /// A tag being added in the tag picker. With `allowsKeepingWhole`, pasted text which can also be added as it is.
        case newTag(allowsKeepingWhole: Bool)
        /// A tag of the library, from the tag selector.
        case libraryTag
    }

    enum Result {
        case tags([String])
        case delete
    }

    private enum Mode: Hashable {
        case split
        case edit
        case delete
    }

    /// Synced tags must be shorter than this (`Zotero.Tags.MAX_SYNC_LENGTH`).
    static let maxLength = 255
    /// Delimiters which make a pasted tag look like several tags, as on desktop.
    static let pasteDelimiters: [Character] = [",", ";"]

    let tag: String
    let context: Context
    let completion: (Result?) -> Void

    @State private var mode: Mode = .split
    @State private var delimiter: String
    @State private var unchecked: Set<String> = []
    @State private var edited: String

    init(tag: String, delimiter: String, context: Context, completion: @escaping (Result?) -> Void) {
        self.tag = tag
        self.context = context
        self.completion = completion
        _delimiter = State(initialValue: delimiter)
        _edited = State(initialValue: tag)
    }

    /// The delimiter which pasted text looks split by (a letter or digit, the delimiter and a letter or digit), if any.
    static func pasteDelimiter(in text: String) -> String? {
        let pattern = "[\\p{L}\\p{N}]+\\s*([,;])\\s*[\\p{L}\\p{N}]+"
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return text[range].first(where: { pasteDelimiters.contains($0) }).flatMap({ String($0) })
    }

    /// Lines of pasted text, each of which desktop adds as a tag.
    static func lines(in text: String) -> [String] {
        return text.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty })
    }

    private var isLong: Bool {
        return tag.count > Self.maxLength
    }

    private var splitTags: [String] {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !delimiter.isEmpty else { return [trimmed] }
        let separator = "\u{0}"
        let pattern = "\\s*" + NSRegularExpression.escapedPattern(for: delimiter) + "\\s*"
        let parts = trimmed.replacingOccurrences(of: pattern, with: separator, options: .regularExpression).components(separatedBy: separator)
        var seen: Set<String> = []
        return parts.filter({ !$0.isEmpty && seen.insert($0).inserted }).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    private var checkedTags: [String] {
        return splitTags.filter({ !unchecked.contains($0) })
    }

    private var canConfirm: Bool {
        switch mode {
        case .split:
            let tags = checkedTags
            guard !tags.isEmpty, !tags.contains(where: { $0.count > Self.maxLength }) else { return false }
            // Splitting a tag of the library into one tag would only rename it
            return context != .libraryTag || (!delimiter.isEmpty && splitTags.count > 1)

        case .edit:
            let length = edited.trimmingCharacters(in: .whitespacesAndNewlines).count
            return length > 0 && length <= Self.maxLength

        case .delete:
            return true
        }
    }

    private var confirmTitle: String {
        switch mode {
        case .split:
            return L10n.Tags.Splitter.saveTags

        case .edit:
            return L10n.Tags.Splitter.saveTag

        case .delete:
            return L10n.Tags.Splitter.deleteTag
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if isLong {
                    Section {
                        Text(context == .libraryTag ? L10n.Tags.Splitter.longMessageLibrary : L10n.Tags.Splitter.longMessage)
                        Text(tag)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                        Picker(selection: $mode) {
                            Text(L10n.Tags.Splitter.split).tag(Mode.split)
                            Text(L10n.Tags.Splitter.edit).tag(Mode.edit)
                            if context == .libraryTag {
                                Text(L10n.Tags.Splitter.delete).tag(Mode.delete)
                            }
                        } label: {
                            EmptyView()
                        }
                        .pickerStyle(.segmented)
                    }
                }

                switch mode {
                case .split:
                    Section {
                        LabeledContent(L10n.Tags.Splitter.splitAt) {
                            TextField(L10n.Tags.Splitter.delimiter, text: $delimiter)
                                .multilineTextAlignment(.trailing)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                    }
                    Section {
                        ForEach(splitTags, id: \.self) { tag in
                            Button {
                                if unchecked.contains(tag) {
                                    unchecked.remove(tag)
                                } else {
                                    unchecked.insert(tag)
                                }
                            } label: {
                                HStack {
                                    Image(systemName: unchecked.contains(tag) ? "circle" : "checkmark.circle.fill")
                                        .foregroundStyle(unchecked.contains(tag) ? Color.secondary : Color.accentColor)
                                    Text(tag)
                                        .foregroundStyle(tag.count > Self.maxLength ? Color.red : Color.primary)
                                }
                            }
                            .accessibilityAddTraits(unchecked.contains(tag) ? [] : .isSelected)
                        }
                    } footer: {
                        Text(L10n.Tags.Splitter.uncheckedNotSaved)
                    }

                case .edit:
                    Section {
                        TextEditor(text: $edited)
                            .frame(minHeight: 140)
                    } footer: {
                        let count = edited.trimmingCharacters(in: .whitespacesAndNewlines).count
                        Text(L10n.Tags.Splitter.characters(count))
                            .foregroundStyle(count > Self.maxLength ? Color.red : Color.secondary)
                    }

                case .delete:
                    Section {
                        Text(L10n.Tags.Splitter.willBeDeleted)
                    }
                }

                if context == .newTag(allowsKeepingWhole: true), !isLong, mode == .split {
                    Section {
                        Button(L10n.Tags.Splitter.dontSplit) {
                            completion(.tags([tag.trimmingCharacters(in: .whitespacesAndNewlines)]))
                        }
                    }
                }
            }
            .navigationTitle(isLong ? L10n.Tags.Splitter.longTitle : L10n.Tags.Splitter.splitTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel) {
                        completion(nil)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, role: mode == .delete ? .destructive : nil) {
                        confirm()
                    }
                    .disabled(!canConfirm)
                }
            }
        }
    }

    private func confirm() {
        switch mode {
        case .split:
            completion(.tags(checkedTags))

        case .edit:
            completion(.tags([edited.trimmingCharacters(in: .whitespacesAndNewlines)]))

        case .delete:
            completion(.delete)
        }
    }
}

/// Desktop's tag color chooser (`tagColorChooser.xhtml`): the color of a tag and its position among the colored tags, which is also its number
/// key.
struct TagColorChooserView: View {
    enum Result {
        case set(color: String, position: Int)
        case remove
    }

    /// Desktop's colors for tags, in its order.
    static let colors: [(hex: String, name: String)] = [
        ("#FF6666", L10n.Tags.Color.red),
        ("#FF8C19", L10n.Tags.Color.orange),
        ("#999999", L10n.Tags.Color.gray),
        ("#5FB236", L10n.Tags.Color.green),
        ("#009980", L10n.Tags.Color.teal),
        ("#2EA8E5", L10n.Tags.Color.blue),
        ("#576DD9", L10n.Tags.Color.purple),
        ("#A28AE5", L10n.Tags.Color.violet),
        ("#A6507B", L10n.Tags.Color.maroon)
    ]

    let tagName: String
    /// Current color of the tag, if it has one.
    let currentColor: String?
    /// Number of colored tags in the library.
    let coloredCount: Int
    let completion: (Result?) -> Void

    @State private var color: String
    @State private var position: Int

    /// - parameter usedColors: Colors of the other colored tags. A newly colored tag gets a color none of them has, as on desktop.
    init(tagName: String, currentColor: String?, currentPosition: Int?, coloredCount: Int, usedColors: [String], completion: @escaping (Result?) -> Void) {
        self.tagName = tagName
        self.currentColor = currentColor
        self.coloredCount = coloredCount
        self.completion = completion
        let initialColor: String
        if let currentColor {
            initialColor = currentColor
        } else {
            let used = Set(usedColors.map({ $0.uppercased() }))
            let unused = Self.colors.map({ $0.hex }).filter({ !used.contains($0) })
            initialColor = unused.randomElement() ?? Self.colors[0].hex
        }
        _color = State(initialValue: initialColor)
        _position = State(initialValue: currentPosition ?? coloredCount)
    }

    private var positionCount: Int {
        return currentColor == nil ? coloredCount + 1 : coloredCount
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(tagName)
                        .font(.headline)
                        .lineLimit(3)
                }

                Section(L10n.Tags.Color.color) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 14) {
                        ForEach(Self.colors, id: \.hex) { option in
                            let isSelected = option.hex.caseInsensitiveCompare(color) == .orderedSame
                            Button {
                                color = option.hex
                            } label: {
                                Circle()
                                    .fill(Color(uiColor: UIColor(hex: option.hex)))
                                    .frame(width: 36, height: 36)
                                    .overlay {
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.body.weight(.bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(option.name)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    Picker(L10n.Tags.Color.position, selection: $position) {
                        ForEach(0..<max(positionCount, 1), id: \.self) { index in
                            Text("\(index + 1)").tag(index)
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.Tags.Color.numberKey(position + 1))
                        Text(L10n.Tags.Color.maxTags(TagColorsSyncState.maxColoredTags))
                    }
                }

                if currentColor != nil {
                    Section {
                        Button(L10n.Tags.Color.remove, role: .destructive) {
                            completion(.remove)
                        }
                    }
                }
            }
            .navigationTitle(L10n.Tags.Color.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel) {
                        completion(nil)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.Tags.Color.set) {
                        completion(.set(color: color, position: position))
                    }
                }
            }
        }
    }
}

extension UIViewController {
    /// Presents a SwiftUI sheet for editing tags. Its completion should call `dismiss`.
    func presentTagEditingSheet<Content: View>(_ content: Content, large: Bool = true) {
        let controller = UIHostingController(rootView: content)
        controller.modalPresentationStyle = .formSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = large ? [.large()] : [.medium(), .large()]
            sheet.prefersGrabberVisible = false
        }
        present(controller, animated: true)
    }
}
