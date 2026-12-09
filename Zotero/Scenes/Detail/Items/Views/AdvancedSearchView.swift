//
//  AdvancedSearchView.swift
//  Zotero
//
//  Editor of an advanced search, modeled on the advanced search of Zotero for desktop: "Find <result type> matching <all/any> of the
//  following", condition rows of condition, operator and value, and groups of conditions. Search filters the items list with it.
//

import SwiftUI

final class AdvancedSearchModel: ObservableObject {
    struct Option: Hashable {
        let value: String
        let label: String
    }

    indirect enum MenuItem: Identifiable {
        case condition(name: String, label: String)
        case submenu(label: String, items: [MenuItem])

        var id: String {
            switch self {
            case .condition(let name, _):
                return name

            case .submenu(let label, _):
                return "submenu." + label
            }
        }

        var label: String {
            switch self {
            case .condition(_, let label), .submenu(let label, _):
                return label
            }
        }
    }

    @Published var search: AdvancedSearch
    let showsIncludeParentsAndChildren: Bool
    let canSave: Bool
    let defaultSaveName: String
    let menu: [MenuItem]
    let itemTypes: [Option]
    let collections: [Option]
    let savedSearches: [Option]
    let users: [Option]
    private let labels: [String: String]

    var onSearch: ((AdvancedSearch) -> Void)?
    var onClear: (() -> Void)?
    var onCancel: (() -> Void)?
    var onSave: ((String, AdvancedSearch) -> Void)?

    init(
        search: AdvancedSearch?,
        canSave: Bool,
        defaultSaveName: String,
        schemaController: SchemaController,
        collections: [Option],
        savedSearches: [Option],
        users: [Option]
    ) {
        let search = search ?? .default
        self.search = search
        showsIncludeParentsAndChildren = search.includeParentsAndChildren
        self.canSave = canSave
        self.defaultSaveName = defaultSaveName
        self.collections = collections
        self.savedSearches = savedSearches
        self.users = users
        itemTypes = schemaController.itemTypes
            .filter({ $0 != ItemTypes.annotation })
            .map({ Option(value: $0, label: schemaController.localized(itemType: $0) ?? $0) })
            .sorted(by: { $0.label.localizedCompare($1.label) == .orderedAscending })

        var labels: [String: String] = [
            "collection": L10n.AdvancedSearch.conditionCollection,
            "savedSearch": L10n.AdvancedSearch.conditionSavedSearch,
            "itemType": L10n.AdvancedSearch.conditionItemType,
            "tag": L10n.AdvancedSearch.conditionTag,
            "numTags": L10n.AdvancedSearch.conditionNumTags,
            "numNotes": L10n.AdvancedSearch.conditionNumNotes,
            "numAttachments": L10n.AdvancedSearch.conditionNumAttachments,
            "numAnnotations": L10n.AdvancedSearch.conditionNumAnnotations,
            "note": L10n.AdvancedSearch.conditionNote,
            "creator": L10n.AdvancedSearch.conditionCreator,
            "dateAdded": L10n.AdvancedSearch.conditionDateAdded,
            "dateModified": L10n.AdvancedSearch.conditionDateModified,
            "anyField": L10n.AdvancedSearch.conditionAnyField,
            "titleCreatorYear": L10n.AdvancedSearch.conditionTitleCreatorYear,
            "year": L10n.AdvancedSearch.conditionYear,
            "key": L10n.AdvancedSearch.conditionKey,
            "fulltextContent": L10n.AdvancedSearch.conditionFulltextContent,
            "fileTypeID": L10n.AdvancedSearch.conditionFileType,
            "attachmentStorageType": L10n.AdvancedSearch.conditionStorageType,
            "lastRead": L10n.AdvancedSearch.conditionLastRead,
            "annotationText": L10n.AdvancedSearch.conditionAnnotationText,
            "annotationComment": L10n.AdvancedSearch.conditionAnnotationComment,
            "annotationType": L10n.AdvancedSearch.conditionAnnotationType,
            "annotationColor": L10n.AdvancedSearch.conditionAnnotationColor,
            "annotationAuthor": L10n.AdvancedSearch.conditionAnnotationAuthor
        ]
        for creator in ["author", "editor", "bookAuthor"] {
            labels[creator] = schemaController.localized(creator: creator) ?? creator
        }

        // Fields of every item type, without the type-specific ones which a base field stands for
        var fields: Set<String> = []
        for itemType in schemaController.itemTypes {
            for field in schemaController.fields(for: itemType) ?? [] where field.baseField == nil {
                fields.insert(field.field)
            }
        }
        fields.subtract(SearchConditionDefinition.specialNames)
        fields.subtract(AnnotationsFieldNames.all)
        for field in fields {
            labels[field] = schemaController.localized(field: field) ?? field
        }
        self.labels = labels

        func condition(_ name: String, label: String? = nil) -> MenuItem {
            return .condition(name: name, label: label ?? labels[name] ?? name)
        }
        func sorted(_ items: [MenuItem]) -> [MenuItem] {
            return items.sorted(by: { $0.label.localizedCompare($1.label) == .orderedAscending })
        }

        var annotation = [
            condition("annotationText", label: L10n.AdvancedSearch.shortText),
            condition("annotationComment", label: L10n.AdvancedSearch.shortComment),
            condition("annotationType", label: L10n.AdvancedSearch.shortType),
            condition("annotationColor", label: L10n.AdvancedSearch.shortColor)
        ]
        if !users.isEmpty {
            annotation.append(condition("annotationAuthor", label: L10n.AdvancedSearch.shortAuthor))
        }
        let attachment = [
            condition("fileTypeID", label: L10n.AdvancedSearch.shortFileType),
            condition("attachmentStorageType", label: L10n.AdvancedSearch.shortStorageType),
            condition("lastRead", label: L10n.AdvancedSearch.shortLastRead)
        ]
        let mainFields = ["date", "publicationTitle", "title"]
        var top: [MenuItem] = [
            .submenu(label: L10n.AdvancedSearch.submenuAnnotation, items: annotation),
            condition("anyField"),
            .submenu(label: L10n.AdvancedSearch.submenuAttachment, items: attachment),
            condition("creator"),
            condition("dateAdded"),
            condition("dateModified"),
            condition("itemType"),
            condition("note"),
            condition("tag")
        ] + mainFields.map({ condition($0) })
        if !collections.isEmpty {
            top.append(condition("collection"))
        }
        if !savedSearches.isEmpty {
            top.append(condition("savedSearch"))
        }
        let more = ["author", "editor", "bookAuthor", "titleCreatorYear", "numTags", "numNotes", "numAttachments", "numAnnotations"].map({ condition($0) })
            + fields.subtracting(mainFields).map({ condition($0) })
        menu = sorted(top) + [.submenu(label: L10n.AdvancedSearch.more, items: sorted(more))]
    }

    func label(for name: String) -> String {
        return labels[name] ?? name
    }

    // MARK: - Values

    func options(for kind: SearchConditionDefinition.ValueKind) -> [Option]? {
        switch kind {
        case .itemType:
            return itemTypes

        case .collection:
            return collections

        case .savedSearch:
            return savedSearches

        case .annotationAuthor:
            return users

        case .fileType:
            let labels = [
                "webpage": L10n.AdvancedSearch.fileTypeWebpage,
                "image": L10n.AdvancedSearch.fileTypeImage,
                "pdf": L10n.AdvancedSearch.fileTypePdf,
                "audio": L10n.AdvancedSearch.fileTypeAudio,
                "video": L10n.AdvancedSearch.fileTypeVideo,
                "document": L10n.AdvancedSearch.fileTypeDocument,
                "presentation": L10n.AdvancedSearch.fileTypePresentation,
                "ebook": L10n.AdvancedSearch.fileTypeEbook
            ]
            return SearchConditionDefinition.fileTypes.map({ Option(value: "\($0.id)", label: labels[$0.name] ?? $0.name) })

        case .storageType:
            return [
                Option(value: "storedFile", label: L10n.AdvancedSearch.storageStoredFile),
                Option(value: "linkedFile", label: L10n.AdvancedSearch.storageLinkedFile),
                Option(value: "webLink", label: L10n.AdvancedSearch.storageWebLink)
            ]

        case .annotationType:
            let labels = [
                "highlight": L10n.AdvancedSearch.annotationTypeHighlight,
                "underline": L10n.AdvancedSearch.annotationTypeUnderline,
                "note": L10n.AdvancedSearch.annotationTypeNote,
                "text": L10n.AdvancedSearch.annotationTypeText,
                "image": L10n.AdvancedSearch.annotationTypeImage,
                "ink": L10n.AdvancedSearch.annotationTypeInk
            ]
            return SearchConditionDefinition.annotationTypes.map({ Option(value: $0, label: labels[$0] ?? $0) })

        case .annotationColor:
            return AnnotationsConfig.allColors.map({ Option(value: $0, label: AnnotationsConfig.colorNames[$0] ?? $0) })

        case .text, .date, .number:
            return nil
        }
    }

    /// The condition with the given name, keeping the operator and value where they still apply.
    func changed(_ condition: SearchCondition, to name: String) -> SearchCondition {
        let old = SearchConditionDefinition.definition(for: condition.name)
        let new = SearchConditionDefinition.definition(for: name)
        var result = condition
        result.condition = name
        if let searchOperator = SearchOperator(rawValue: condition.operator), new.operators.contains(searchOperator) {
            result.operator = searchOperator.rawValue
        } else {
            result.operator = new.operators.first?.rawValue ?? SearchOperator.is.rawValue
        }
        if old.valueKind != new.valueKind || options(for: new.valueKind) != nil {
            result.value = options(for: new.valueKind)?.first?.value ?? ""
        }
        if result.operator == SearchOperator.isInTheLast.rawValue {
            result.value = ""
        }
        return result
    }

    func changed(_ condition: SearchCondition, to searchOperator: SearchOperator) -> SearchCondition {
        var result = condition
        let wasInTheLast = condition.operator == SearchOperator.isInTheLast.rawValue
        result.operator = searchOperator.rawValue
        if wasInTheLast != (searchOperator == .isInTheLast) {
            result.value = ""
        }
        if !searchOperator.hasValue {
            result.value = ""
        }
        return result
    }

    static var newCondition: SearchCondition {
        return SearchCondition(condition: "title", operator: SearchOperator.contains.rawValue, value: "")
    }
}

/// Names of annotation fields, which aren't conditions of their own in the menu.
private enum AnnotationsFieldNames {
    static let all: Set<String> = ["annotationText", "annotationComment", "annotationType", "annotationColor", "annotationPageLabel", "annotationSortIndex", "annotationPosition"]
}

struct AdvancedSearchView: View {
    @ObservedObject var model: AdvancedSearchModel
    @State private var showsSaveAlert = false
    @State private var saveName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                rootHeader
                AdvancedSearchGroupView(group: $model.search.root, depth: 0, parentLevel: model.search.root.resultLevel, model: model, onRemove: nil, onUngroup: nil)
                options
                if containsFulltextCondition(model.search.root) {
                    Text(L10n.AdvancedSearch.fulltextUnavailable)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                buttons
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(L10n.AdvancedSearch.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.cancel) {
                    model.onCancel?()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.AdvancedSearch.search) {
                    model.onSearch?(model.search)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .alert(L10n.AdvancedSearch.saveTitle, isPresented: $showsSaveAlert) {
            TextField(model.defaultSaveName, text: $saveName)
            Button(L10n.cancel, role: .cancel) {}
            Button(L10n.save) {
                let name = saveName.trimmingCharacters(in: .whitespacesAndNewlines)
                model.onSave?(name.isEmpty ? model.defaultSaveName : name, model.search)
            }
        } message: {
            Text(L10n.AdvancedSearch.saveMessage)
        }
    }

    private var rootHeader: some View {
        HStack(spacing: 6) {
            Text(L10n.AdvancedSearch.find)
            Menu {
                Picker("", selection: $model.search.root.resultLevel) {
                    ForEach(SearchResultLevel.allCases, id: \.self) { level in
                        Text(resultLevelLabel(level)).tag(level)
                    }
                }
            } label: {
                MenuLabel(text: resultLevelLabel(model.search.root.resultLevel))
            }
            Text(L10n.AdvancedSearch.matching)
            JoinModeMenu(joinMode: $model.search.root.joinMode)
            Text(L10n.AdvancedSearch.ofTheFollowing)
        }
        .font(.body)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.search.root.containsCollectionCondition {
                Toggle(L10n.AdvancedSearch.searchSubcollections, isOn: $model.search.recursive)
            }
            if model.showsIncludeParentsAndChildren {
                Toggle(L10n.AdvancedSearch.includeParentsAndChildren, isOn: $model.search.includeParentsAndChildren)
            }
        }
    }

    private var buttons: some View {
        HStack {
            Button(L10n.AdvancedSearch.clear) {
                model.search = .default
                model.onClear?()
            }
            .buttonStyle(.bordered)
            Spacer()
            if model.canSave {
                Button(L10n.AdvancedSearch.save) {
                    saveName = ""
                    showsSaveAlert = true
                }
                .buttonStyle(.bordered)
            }
            Button(L10n.AdvancedSearch.search) {
                model.onSearch?(model.search)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.top, 8)
    }

    private func containsFulltextCondition(_ group: SearchGroup) -> Bool {
        return group.children.contains(where: { node in
            switch node.kind {
            case .condition(let condition):
                return condition.name == "fulltextContent"

            case .group(let group):
                return containsFulltextCondition(group)
            }
        })
    }

    private func resultLevelLabel(_ level: SearchResultLevel) -> String {
        switch level {
        case .any:
            return L10n.AdvancedSearch.levelAny

        case .item:
            return L10n.AdvancedSearch.levelItem

        case .attachment:
            return L10n.AdvancedSearch.levelAttachment

        case .note:
            return L10n.AdvancedSearch.levelNote

        case .annotation:
            return L10n.AdvancedSearch.levelAnnotation
        }
    }
}

private struct MenuLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 2) {
            Text(text)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2)
        }
        .foregroundColor(Asset.Colors.zoteroBlueWithDarkMode.swiftUIColor)
    }
}

private struct JoinModeMenu: View {
    @Binding var joinMode: SearchJoinMode

    var body: some View {
        Menu {
            Picker("", selection: $joinMode) {
                Text(L10n.AdvancedSearch.joinAll).tag(SearchJoinMode.all)
                Text(L10n.AdvancedSearch.joinAny).tag(SearchJoinMode.any)
            }
        } label: {
            MenuLabel(text: joinMode == .all ? L10n.AdvancedSearch.joinAll : L10n.AdvancedSearch.joinAny)
        }
    }
}

/// The conditions and nested groups of a group.
private struct AdvancedSearchGroupView: View {
    @Binding var group: SearchGroup
    let depth: Int
    /// Level of the items the group's conditions are mapped to.
    let parentLevel: SearchResultLevel
    @ObservedObject var model: AdvancedSearchModel
    let onRemove: (() -> Void)?
    let onUngroup: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if depth > 0 {
                groupHeader
            }
            ForEach(group.children) { node in
                switch node.kind {
                case .condition:
                    AdvancedSearchConditionRow(
                        condition: conditionBinding(for: node.id),
                        model: model,
                        onAdd: { add(SearchNode.condition(copy(of: node)), after: node.id) },
                        onGroup: { wrapInGroup(node.id) },
                        onRemove: canRemove ? { remove(node.id) } : nil
                    )

                case .group:
                    AdvancedSearchGroupView(
                        group: groupBinding(for: node.id),
                        depth: depth + 1,
                        parentLevel: group.resultLevel == .any ? parentLevel : group.resultLevel,
                        model: model,
                        onRemove: { remove(node.id) },
                        onUngroup: { ungroup(node.id) }
                    )
                }
            }
        }
        .padding(depth > 0 ? 10 : 0)
        .background {
            if depth > 0 {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(.separator))
            }
        }
    }

    private var groupHeader: some View {
        HStack(spacing: 6) {
            Text(L10n.AdvancedSearch.match)
            JoinModeMenu(joinMode: $group.joinMode)
            Text(L10n.AdvancedSearch.ofTheFollowing)
            Menu {
                Picker("", selection: $group.resultLevel) {
                    Text(L10n.AdvancedSearch.bindingSeparate).tag(SearchResultLevel.any)
                    Text(L10n.AdvancedSearch.bindingAttachment).tag(SearchResultLevel.attachment)
                    Text(L10n.AdvancedSearch.bindingNote).tag(SearchResultLevel.note)
                    Text(L10n.AdvancedSearch.bindingAnnotation).tag(SearchResultLevel.annotation)
                }
            } label: {
                MenuLabel(text: bindingLabel(group.resultLevel))
            }
            Spacer(minLength: 0)
            Menu {
                Button {
                    group.children.append(.condition(AdvancedSearchModel.newCondition))
                } label: {
                    Label(L10n.AdvancedSearch.addCondition, systemImage: "plus")
                }
                if let onUngroup {
                    Button(action: onUngroup) {
                        Label(L10n.AdvancedSearch.ungroup, systemImage: "rectangle.expand.vertical")
                    }
                }
                if let onRemove {
                    Button(role: .destructive, action: onRemove) {
                        Label(L10n.AdvancedSearch.removeGroup, systemImage: "minus.circle")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .imageScale(.large)
            }
            .accessibilityLabel(L10n.AdvancedSearch.groupActions)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private func bindingLabel(_ level: SearchResultLevel) -> String {
        switch level {
        case .attachment:
            return L10n.AdvancedSearch.bindingAttachment

        case .note:
            return L10n.AdvancedSearch.bindingNote

        case .annotation:
            return L10n.AdvancedSearch.bindingAnnotation

        case .any, .item:
            return L10n.AdvancedSearch.bindingSeparate
        }
    }

    /// The last condition of the search stays, as on desktop.
    private var canRemove: Bool {
        return depth > 0 || group.children.count > 1
    }

    private func copy(of node: SearchNode) -> SearchCondition {
        guard case .condition(var condition) = node.kind else { return AdvancedSearchModel.newCondition }
        let definition = SearchConditionDefinition.definition(for: condition.name)
        condition.value = model.options(for: definition.valueKind)?.first?.value ?? ""
        return condition
    }

    private func index(of id: UUID) -> Int? {
        return group.children.firstIndex(where: { $0.id == id })
    }

    private func add(_ node: SearchNode, after id: UUID) {
        guard let index = index(of: id) else { return }
        group.children.insert(node, at: index + 1)
    }

    private func remove(_ id: UUID) {
        guard let index = index(of: id) else { return }
        group.children.remove(at: index)
    }

    private func wrapInGroup(_ id: UUID) {
        guard let index = index(of: id) else { return }
        let node = group.children[index]
        group.children[index] = .group(SearchGroup(children: [node]))
    }

    private func ungroup(_ id: UUID) {
        guard let index = index(of: id), case .group(let nested) = group.children[index].kind else { return }
        group.children.replaceSubrange(index...index, with: nested.children)
    }

    private func conditionBinding(for id: UUID) -> Binding<SearchCondition> {
        return Binding(
            get: {
                guard let index = index(of: id), case .condition(let condition) = group.children[index].kind else { return AdvancedSearchModel.newCondition }
                return condition
            },
            set: { condition in
                guard let index = index(of: id) else { return }
                group.children[index].kind = .condition(condition)
            }
        )
    }

    private func groupBinding(for id: UUID) -> Binding<SearchGroup> {
        return Binding(
            get: {
                guard let index = index(of: id), case .group(let nested) = group.children[index].kind else { return SearchGroup() }
                return nested
            },
            set: { nested in
                guard let index = index(of: id) else { return }
                group.children[index].kind = .group(nested)
            }
        )
    }
}

/// A condition: its condition, operator and value.
private struct AdvancedSearchConditionRow: View {
    @Binding var condition: SearchCondition
    @ObservedObject var model: AdvancedSearchModel
    let onAdd: () -> Void
    let onGroup: () -> Void
    let onRemove: (() -> Void)?

    private var definition: SearchConditionDefinition {
        return SearchConditionDefinition.definition(for: condition.name)
    }

    private var searchOperator: SearchOperator? {
        return SearchOperator(rawValue: condition.operator)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Menu {
                    ForEach(model.menu) { item in
                        menuContent(for: item)
                    }
                } label: {
                    MenuLabel(text: model.label(for: condition.name))
                }
                Menu {
                    Picker("", selection: operatorBinding) {
                        ForEach(definition.operators, id: \.self) { searchOperator in
                            Text(label(for: searchOperator)).tag(searchOperator)
                        }
                    }
                } label: {
                    MenuLabel(text: searchOperator.map({ label(for: $0) }) ?? condition.operator)
                }
                Spacer(minLength: 0)
                Menu {
                    Button(action: onAdd) {
                        Label(L10n.AdvancedSearch.addCondition, systemImage: "plus")
                    }
                    Button(action: onGroup) {
                        Label(L10n.AdvancedSearch.addGroup, systemImage: "rectangle.stack.badge.plus")
                    }
                    if let onRemove {
                        Button(role: .destructive, action: onRemove) {
                            Label(L10n.AdvancedSearch.removeCondition, systemImage: "minus.circle")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .imageScale(.large)
                }
                .accessibilityLabel(L10n.AdvancedSearch.conditionActions)
            }
            .lineLimit(1)
            if searchOperator?.hasValue ?? true {
                valueEditor
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func menuContent(for item: AdvancedSearchModel.MenuItem) -> AnyView {
        switch item {
        case .condition(let name, let label):
            return AnyView(Button {
                condition = model.changed(condition, to: name)
            } label: {
                if name == condition.name {
                    Label(label, systemImage: "checkmark")
                } else {
                    Text(label)
                }
            })

        case .submenu(let label, let items):
            return AnyView(Menu(label) {
                ForEach(items) { item in
                    menuContent(for: item)
                }
            })
        }
    }

    private var operatorBinding: Binding<SearchOperator> {
        return Binding(
            get: { searchOperator ?? .is },
            set: { condition = model.changed(condition, to: $0) }
        )
    }

    @ViewBuilder
    private var valueEditor: some View {
        if searchOperator == .isInTheLast {
            InTheLastEditor(value: $condition.value)
        } else if let options = model.options(for: definition.valueKind) {
            Picker(L10n.AdvancedSearch.value, selection: $condition.value) {
                ForEach(withCurrentValue(options), id: \.value) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        } else {
            TextField(placeholder, text: $condition.value)
                .textFieldStyle(.roundedBorder)
                .keyboardType(definition.valueKind == .number ? .numbersAndPunctuation : .default)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    model.onSearch?(model.search)
                }
        }
    }

    /// The options, and the condition's value if it's none of them (e.g. a collection which was deleted).
    private func withCurrentValue(_ options: [AdvancedSearchModel.Option]) -> [AdvancedSearchModel.Option] {
        guard !options.contains(where: { $0.value == condition.value }) else { return options }
        return options + [AdvancedSearchModel.Option(value: condition.value, label: condition.value)]
    }

    private var placeholder: String {
        switch definition.valueKind {
        case .date:
            return L10n.AdvancedSearch.datePlaceholder

        default:
            return L10n.AdvancedSearch.value
        }
    }

    private func label(for searchOperator: SearchOperator) -> String {
        switch searchOperator {
        case .is:
            return L10n.AdvancedSearch.opIs

        case .isNot:
            return L10n.AdvancedSearch.opIsNot

        case .beginsWith:
            return L10n.AdvancedSearch.opBeginsWith

        case .contains:
            return L10n.AdvancedSearch.opContains

        case .doesNotContain:
            return L10n.AdvancedSearch.opDoesNotContain

        case .isLessThan:
            return L10n.AdvancedSearch.opIsLessThan

        case .isGreaterThan:
            return L10n.AdvancedSearch.opIsGreaterThan

        case .isBefore:
            return L10n.AdvancedSearch.opIsBefore

        case .isAfter:
            return L10n.AdvancedSearch.opIsAfter

        case .isInTheLast:
            return L10n.AdvancedSearch.opIsInTheLast

        case .isEmpty:
            return L10n.AdvancedSearch.opIsEmpty

        case .isNotEmpty:
            return L10n.AdvancedSearch.opIsNotEmpty
        }
    }
}

/// "Is in the last" value: a number and days, months or years, stored as e.g. "3 days".
private struct InTheLastEditor: View {
    @Binding var value: String

    private static let units = ["days", "months", "years"]

    private var count: Binding<String> {
        return Binding(
            get: { value.split(separator: " ").first.map(String.init) ?? "" },
            set: { value = "\($0.trimmingCharacters(in: .whitespaces)) \(unit.wrappedValue)" }
        )
    }

    private var unit: Binding<String> {
        return Binding(
            get: {
                let parts = value.split(separator: " ")
                return parts.count > 1 && Self.units.contains(String(parts[1])) ? String(parts[1]) : "days"
            },
            set: { value = "\(count.wrappedValue) \($0)" }
        )
    }

    var body: some View {
        HStack {
            TextField("", text: count)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.numberPad)
                .frame(maxWidth: 100)
            Picker("", selection: unit) {
                Text(L10n.AdvancedSearch.unitDays).tag("days")
                Text(L10n.AdvancedSearch.unitMonths).tag("months")
                Text(L10n.AdvancedSearch.unitYears).tag("years")
            }
            .pickerStyle(.menu)
            .labelsHidden()
            Spacer()
        }
    }
}
