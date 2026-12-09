//
//  AdvancedSearch.swift
//  Zotero
//
//  An advanced search, as in Zotero for desktop. Its conditions are those of desktop and of saved searches, a list of
//  (condition, operator, value) triples, so a search made here can be saved and synced, and a saved search from desktop can be read.
//
//  The list is read into a tree of groups like the editor of desktop shows it: the root group says which items are found (any items,
//  top-level items, attachments, notes or annotations) and whether all or any of its conditions must match. A nested group is written
//  between `groupStart` and `groupEnd`, with its own join mode and, if its conditions must match the same attachment, note or annotation,
//  a result level.
//

import Foundation

/// A condition as stored in a saved search.
struct SearchCondition: Equatable, Hashable {
    var condition: String
    var `operator`: String
    var value: String

    /// The condition without its mode (e.g. "fulltextContent/regexp").
    var name: String {
        return condition.split(separator: "/", maxSplits: 1).first.map(String.init) ?? condition
    }
}

enum SearchOperator: String, CaseIterable {
    // In the order of the menu of desktop.
    case `is`, isNot, beginsWith, contains, doesNotContain, isLessThan, isGreaterThan, isBefore, isAfter, isInTheLast, isEmpty, isNotEmpty

    /// Whether the operator matches the items which don't match its positive counterpart.
    var isNegated: Bool {
        switch self {
        case .isNot, .doesNotContain, .isEmpty:
            return true

        default:
            return false
        }
    }

    /// The operator whose matches this one excludes, or itself.
    var positive: SearchOperator {
        switch self {
        case .isNot:
            return .is

        case .doesNotContain:
            return .contains

        case .isEmpty:
            return .isNotEmpty

        default:
            return self
        }
    }

    var hasValue: Bool {
        return self != .isEmpty && self != .isNotEmpty
    }
}

/// The kind of items a search finds, or which a nested group's conditions must match together.
enum SearchResultLevel: String, CaseIterable {
    case any, item, attachment, note, annotation
}

enum SearchJoinMode: String {
    case all, any
}

struct SearchGroup: Equatable {
    var joinMode: SearchJoinMode
    /// At the root, the items found (`.any` when the search doesn't say). In a nested group, the attachment, note or annotation which its
    /// conditions must all match, or `.any` when they match separately.
    var resultLevel: SearchResultLevel
    var children: [SearchNode]

    init(joinMode: SearchJoinMode = .all, resultLevel: SearchResultLevel = .any, children: [SearchNode] = []) {
        self.joinMode = joinMode
        self.resultLevel = resultLevel
        self.children = children
    }

    var containsCollectionCondition: Bool {
        return children.contains(where: { node in
            switch node.kind {
            case .condition(let condition):
                return condition.name == "collection"

            case .group(let group):
                return group.containsCollectionCondition
            }
        })
    }
}

struct SearchNode: Equatable, Identifiable {
    enum Kind: Equatable {
        case condition(SearchCondition)
        case group(SearchGroup)
    }

    let id: UUID
    var kind: Kind

    init(_ kind: Kind) {
        id = UUID()
        self.kind = kind
    }

    static func condition(_ condition: SearchCondition) -> SearchNode {
        return SearchNode(.condition(condition))
    }

    static func group(_ group: SearchGroup) -> SearchNode {
        return SearchNode(.group(group))
    }

    static func == (lhs: SearchNode, rhs: SearchNode) -> Bool {
        return lhs.kind == rhs.kind
    }
}

struct AdvancedSearch: Equatable {
    var root: SearchGroup
    /// Collection conditions include the subcollections.
    var recursive: Bool
    /// Legacy: matching items bring their parents and children along. Kept when a saved search has it.
    var includeParentsAndChildren: Bool
    /// Flags this app doesn't edit (e.g. `unfiled`, `publications`), written back unchanged.
    var otherFlags: [SearchCondition]

    /// Top-level items whose title contains anything, which is what desktop starts a new search with.
    static var `default`: AdvancedSearch {
        let title = SearchCondition(condition: "title", operator: SearchOperator.contains.rawValue, value: "")
        return AdvancedSearch(root: SearchGroup(resultLevel: .item, children: [.condition(title)]), recursive: false, includeParentsAndChildren: false, otherFlags: [])
    }

    private static let flags: Set<String> = ["deleted", "includeDeleted", "unfiled", "retracted", "publications", "feed", "includeParents", "includeChildren"]

    init(root: SearchGroup, recursive: Bool, includeParentsAndChildren: Bool, otherFlags: [SearchCondition]) {
        self.root = root
        self.recursive = recursive
        self.includeParentsAndChildren = includeParentsAndChildren
        self.otherFlags = otherFlags
    }

    /// Reads the conditions of a saved search.
    init(conditions: [SearchCondition]) {
        var stack: [SearchGroup] = [SearchGroup()]
        // Whether each group on the stack has had its join mode, the first one counts
        var hasJoinMode: [Bool] = [false]
        var recursive = false
        var includeParentsAndChildren = false
        var noChildren = false
        var otherFlags: [SearchCondition] = []

        for condition in conditions {
            switch condition.name {
            case "groupStart":
                stack.append(SearchGroup())
                hasJoinMode.append(false)

            case "groupEnd":
                guard stack.count > 1 else { continue }
                let group = stack.removeLast()
                hasJoinMode.removeLast()
                stack[stack.count - 1].children.append(.group(group))

            case "joinMode":
                guard !hasJoinMode[hasJoinMode.count - 1] else { continue }
                hasJoinMode[hasJoinMode.count - 1] = true
                stack[stack.count - 1].joinMode = SearchJoinMode(rawValue: condition.operator) ?? .all

            case "resultLevel":
                stack[stack.count - 1].resultLevel = SearchResultLevel(rawValue: condition.operator) ?? .any

            case "recursive":
                recursive = condition.operator == "true"

            case "includeParentsAndChildren":
                includeParentsAndChildren = condition.operator == "true"

            case "noChildren":
                noChildren = condition.operator == "true"

            case "childNote":
                // Obsolete, desktop reads it as a note of a top-level item
                var note = condition
                note.condition = "note"
                stack[stack.count - 1].children.append(.condition(note))
                noChildren = true

            case "collection", "savedSearch":
                var condition = condition
                // Legacy values are "<libraryID>_<key>"
                if let index = condition.value.lastIndex(of: "_") {
                    condition.value = String(condition.value[condition.value.index(after: index)...])
                }
                stack[stack.count - 1].children.append(.condition(condition))

            default:
                if Self.flags.contains(condition.name) {
                    otherFlags.append(condition)
                } else {
                    stack[stack.count - 1].children.append(.condition(condition))
                }
            }
        }
        // Groups left open end with the search
        while stack.count > 1 {
            let group = stack.removeLast()
            stack[stack.count - 1].children.append(.group(group))
        }

        var root = stack[0]
        if noChildren && root.resultLevel == .any {
            root.resultLevel = .item
        }
        self.init(root: root, recursive: recursive, includeParentsAndChildren: includeParentsAndChildren, otherFlags: otherFlags)
    }

    /// The conditions to save, in the order desktop writes them.
    var conditions: [SearchCondition] {
        var conditions = Self.conditions(of: root)
        if recursive && root.containsCollectionCondition {
            conditions.append(SearchCondition(condition: "recursive", operator: "true", value: ""))
        }
        if includeParentsAndChildren {
            conditions.append(SearchCondition(condition: "includeParentsAndChildren", operator: "true", value: ""))
        }
        conditions.append(contentsOf: otherFlags)
        return conditions
    }

    private static func conditions(of group: SearchGroup) -> [SearchCondition] {
        var conditions: [SearchCondition] = []
        if group.joinMode == .any {
            conditions.append(SearchCondition(condition: "joinMode", operator: SearchJoinMode.any.rawValue, value: ""))
        }
        if group.resultLevel != .any {
            conditions.append(SearchCondition(condition: "resultLevel", operator: group.resultLevel.rawValue, value: ""))
        }
        for child in group.children {
            switch child.kind {
            case .condition(let condition):
                conditions.append(condition)

            case .group(let group):
                conditions.append(SearchCondition(condition: "groupStart", operator: "true", value: ""))
                conditions.append(contentsOf: Self.conditions(of: group))
                conditions.append(SearchCondition(condition: "groupEnd", operator: "true", value: ""))
            }
        }
        return conditions
    }
}

// MARK: - Conditions

/// What a condition of the menu compares and how its value is entered.
struct SearchConditionDefinition {
    enum ValueKind {
        case text, date, number, itemType, collection, savedSearch, fileType, storageType, annotationType, annotationColor, annotationAuthor
    }

    /// Kinds of items which a condition looks at, see `AdvancedSearchEvaluator`.
    enum Level {
        /// Top-level items.
        case item
        /// Top-level items and attachments (title, URL, accessed).
        case itemOrAttachment
        case attachment
        case note
        case annotation
        /// Every item, and an item matches when one of its children does (tags).
        case any
    }

    let name: String
    let operators: [SearchOperator]
    let level: Level
    let valueKind: ValueKind

    private static let textOperators: [SearchOperator] = [.is, .isNot, .contains, .doesNotContain]
    private static let fieldOperators: [SearchOperator] = [.is, .isNot, .beginsWith, .contains, .doesNotContain, .isEmpty, .isNotEmpty]
    private static let creatorOperators: [SearchOperator] = [.is, .isNot, .contains, .doesNotContain, .isEmpty, .isNotEmpty]
    private static let dateOperators: [SearchOperator] = [.is, .isNot, .isBefore, .isAfter, .isInTheLast]
    private static let countOperators: [SearchOperator] = [.is, .isNot, .isLessThan, .isGreaterThan]
    private static let containsOperators: [SearchOperator] = [.contains, .doesNotContain]
    private static let isOperators: [SearchOperator] = [.is, .isNot]

    /// Fields compared as dates, and as numbers.
    static let dateFields: Set<String> = ["date", "accessDate"]
    static let numberFields: Set<String> = ["pages", "numPages", "numberOfVolumes", "section", "seriesNumber", "issue"]
    /// Fields which attachments have too.
    static let attachmentFields: Set<String> = ["title", "url", "accessDate"]

    private static let special: [String: SearchConditionDefinition] = {
        let definitions = [
            SearchConditionDefinition(name: "collection", operators: isOperators, level: .item, valueKind: .collection),
            SearchConditionDefinition(name: "savedSearch", operators: isOperators, level: .any, valueKind: .savedSearch),
            SearchConditionDefinition(name: "dateAdded", operators: dateOperators, level: .item, valueKind: .date),
            SearchConditionDefinition(name: "dateModified", operators: dateOperators, level: .item, valueKind: .date),
            SearchConditionDefinition(name: "itemType", operators: isOperators, level: .item, valueKind: .itemType),
            SearchConditionDefinition(name: "tag", operators: textOperators, level: .any, valueKind: .text),
            SearchConditionDefinition(name: "numTags", operators: countOperators, level: .item, valueKind: .number),
            SearchConditionDefinition(name: "numNotes", operators: countOperators, level: .item, valueKind: .number),
            SearchConditionDefinition(name: "numAttachments", operators: countOperators, level: .item, valueKind: .number),
            SearchConditionDefinition(name: "numAnnotations", operators: countOperators, level: .item, valueKind: .number),
            SearchConditionDefinition(name: "note", operators: containsOperators, level: .note, valueKind: .text),
            SearchConditionDefinition(name: "creator", operators: creatorOperators, level: .item, valueKind: .text),
            SearchConditionDefinition(name: "author", operators: creatorOperators, level: .item, valueKind: .text),
            SearchConditionDefinition(name: "editor", operators: creatorOperators, level: .item, valueKind: .text),
            SearchConditionDefinition(name: "bookAuthor", operators: creatorOperators, level: .item, valueKind: .text),
            SearchConditionDefinition(name: "anyField", operators: [.is, .isNot, .beginsWith, .contains, .doesNotContain], level: .item, valueKind: .text),
            SearchConditionDefinition(name: "titleCreatorYear", operators: [.is, .isNot, .beginsWith, .contains, .doesNotContain], level: .item, valueKind: .text),
            SearchConditionDefinition(name: "year", operators: textOperators, level: .item, valueKind: .text),
            SearchConditionDefinition(name: "key", operators: [.is, .isNot, .beginsWith], level: .any, valueKind: .text),
            SearchConditionDefinition(name: "fulltextContent", operators: containsOperators, level: .attachment, valueKind: .text),
            SearchConditionDefinition(name: "fileTypeID", operators: isOperators, level: .attachment, valueKind: .fileType),
            SearchConditionDefinition(name: "attachmentStorageType", operators: isOperators, level: .attachment, valueKind: .storageType),
            SearchConditionDefinition(name: "lastRead", operators: dateOperators, level: .attachment, valueKind: .date),
            SearchConditionDefinition(name: "annotationText", operators: containsOperators, level: .annotation, valueKind: .text),
            SearchConditionDefinition(name: "annotationComment", operators: containsOperators, level: .annotation, valueKind: .text),
            SearchConditionDefinition(name: "annotationType", operators: isOperators, level: .annotation, valueKind: .annotationType),
            SearchConditionDefinition(name: "annotationColor", operators: isOperators, level: .annotation, valueKind: .annotationColor),
            SearchConditionDefinition(name: "annotationAuthor", operators: isOperators, level: .annotation, valueKind: .annotationAuthor)
        ]
        return Dictionary(uniqueKeysWithValues: definitions.map({ ($0.name, $0) }))
    }()

    /// Conditions which aren't item fields.
    static var specialNames: Set<String> {
        return Set(special.keys)
    }

    /// The definition of a condition; any other name is an item field.
    static func definition(for name: String) -> SearchConditionDefinition {
        if let definition = special[name] {
            return definition
        }
        let level: Level = attachmentFields.contains(name) ? .itemOrAttachment : .item
        if dateFields.contains(name) {
            return SearchConditionDefinition(name: name, operators: dateOperators + [.isEmpty, .isNotEmpty], level: level, valueKind: .date)
        }
        if numberFields.contains(name) {
            return SearchConditionDefinition(
                name: name,
                operators: [.is, .isNot, .contains, .doesNotContain, .isLessThan, .isGreaterThan, .isEmpty, .isNotEmpty],
                level: level,
                valueKind: .number
            )
        }
        return SearchConditionDefinition(name: name, operators: fieldOperators, level: level, valueKind: .text)
    }

    /// Attachment file types of desktop, by id, with the MIME types (or their beginnings) of each.
    static let fileTypes: [(id: Int, name: String, mimeTypes: [String])] = [
        (1, "webpage", ["text/html"]),
        (2, "image", ["image/", "application/vnd.oasis.opendocument.graphics", "application/vnd.oasis.opendocument.image"]),
        (3, "pdf", ["application/pdf"]),
        (4, "audio", ["audio/", "x-pn-realaudio", "application/ogg", "application/x-killustrator"]),
        (5, "video", ["video/", "application/x-shockwave-flash"]),
        (6, "document", [
            "text/plain", "application/rtf", "application/msword", "text/xml", "application/postscript", "application/wordperfect5.1",
            "application/x-latex", "application/x-tex", "application/x-kword", "application/x-kspread", "application/x-kchart",
            "application/vnd.oasis.opendocument.chart", "application/vnd.oasis.opendocument.database", "application/vnd.oasis.opendocument.formula",
            "application/vnd.oasis.opendocument.spreadsheet", "application/vnd.oasis.opendocument.text"
        ]),
        (7, "presentation", ["application/powerpoint", "application/vnd.oasis.opendocument.presentation", "application/x-kpresenter", "application/vnd.ms-powerpoint"]),
        (8, "ebook", ["application/epub+zip", "application/epub"])
    ]

    /// Storage types of attachments and their link modes.
    static let storageTypes: [(value: String, linkModes: [LinkMode])] = [
        ("storedFile", [.importedFile, .importedUrl]),
        ("linkedFile", [.linkedFile]),
        ("webLink", [.linkedUrl])
    ]

    static let annotationTypes = ["highlight", "underline", "note", "text", "image", "ink"]
}
