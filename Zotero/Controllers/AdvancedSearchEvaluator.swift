//
//  AdvancedSearchEvaluator.swift
//  Zotero
//
//  Finds the items which match an `AdvancedSearch`, the way Zotero for desktop does with SQL.
//
//  Each condition matches a set of items. A negated operator (is not, does not contain, is empty) matches the items which its positive
//  counterpart doesn't, so "does not contain" also matches items without the value. The sets of a group's conditions are intersected
//  ("all") or joined ("any").
//
//  A group finds items of one kind (its result level), and a condition on another kind is mapped to it: up from a child to its parent
//  (a note's text makes its top-level item match), or down from a parent to its children (a title makes the item's attachments match when
//  attachments are searched). A nested group with a result level makes its conditions match the same attachment, note or annotation, and
//  its result is mapped to the level of its parent. With "any items" nothing is mapped and each item matches on its own.
//

import Foundation

import CocoaLumberjackSwift
import RealmSwift

final class AdvancedSearchEvaluator {
    private enum Kind {
        case regular, attachment, note, annotation
    }

    private let database: Realm
    private let libraryId: LibraryIdentifier
    /// Items of the library which searches look at: not deleted, not in the trash.
    private let items: Results<RItem>
    private var kinds: [String: Kind] = [:]
    private var parents: [String: String] = [:]
    private var children: [String: [String]] = [:]
    private var universes: [SearchResultLevel: Set<String>] = [:]
    /// Saved searches being evaluated, so one which refers to itself doesn't loop.
    private var evaluatedSearches: Set<String> = []
    private var parsedDates: [String: String?] = [:]

    /// Not shared between evaluators: `DateParser` isn't thread-safe, and searches are evaluated on the main thread and in the background.
    private let dateParser = DateParser()
    /// Fields which aren't data of the item, so "Any Field" doesn't look at them.
    private static let nonDataFields = [
        FieldKeys.Item.note,
        FieldKeys.Item.Attachment.contentType,
        FieldKeys.Item.Attachment.linkMode,
        "charset", "md5", "mtime", "filename", "path"
    ]

    init(database: Realm, libraryId: LibraryIdentifier) {
        self.database = database
        self.libraryId = libraryId
        items = database.objects(RItem.self).filter(.library(with: libraryId)).filter(.deleted(false)).filter(.isTrash(false)).filter(.notSyncState(.dirty))
        loadHierarchy()
    }

    private func loadHierarchy() {
        var all: Set<String> = []
        var topLevel: Set<String> = []
        var attachments: Set<String> = []
        var notes: Set<String> = []
        var annotations: Set<String> = []

        for item in items {
            let key = item.key
            all.insert(key)
            switch item.rawType {
            case ItemTypes.attachment:
                kinds[key] = .attachment
                attachments.insert(key)

            case ItemTypes.note:
                kinds[key] = .note
                notes.insert(key)

            case ItemTypes.annotation:
                kinds[key] = .annotation
                annotations.insert(key)

            default:
                kinds[key] = .regular
            }
            if let parentKey = item.parent?.key {
                parents[key] = parentKey
                children[parentKey, default: []].append(key)
            } else {
                topLevel.insert(key)
            }
        }

        universes = [.any: all, .item: topLevel, .attachment: attachments, .note: notes, .annotation: annotations]
    }

    // MARK: - Searching

    /// Keys of the items found, of the search's result level.
    func matchingKeys(for search: AdvancedSearch) -> Set<String> {
        let level = search.root.resultLevel
        var result = evaluate(group: search.root, at: level, recursive: search.recursive) ?? universe(level)
        for flag in search.otherFlags where flag.operator == "true" {
            let matches: Set<String>
            switch flag.name {
            case "unfiled":
                matches = keys(of: items.filter("parent = nil AND collections.@count == 0"))

            case "publications":
                matches = keys(of: items.filter("inPublications = true"))

            default:
                continue
            }
            result.formIntersection(level == .any ? matches : map(matches, to: level))
        }
        return result
    }

    /// Keys of the top-level items which are, or contain, the items found.
    func topLevelKeys(for search: AdvancedSearch) -> Set<String> {
        return map(matchingKeys(for: search), to: .item)
    }

    private func universe(_ level: SearchResultLevel) -> Set<String> {
        return universes[level] ?? []
    }

    /// Items of the group's conditions at the given level, or `nil` when the group has no conditions to apply.
    private func evaluate(group: SearchGroup, at level: SearchResultLevel, recursive: Bool) -> Set<String>? {
        var result: Set<String>?
        for child in group.children {
            let matches: Set<String>?
            switch child.kind {
            case .condition(let condition):
                matches = evaluate(condition: condition, at: level, recursive: recursive)

            case .group(let nested):
                if nested.resultLevel == .any {
                    matches = evaluate(group: nested, at: level, recursive: recursive)
                } else {
                    // Conditions of the same attachment, note or annotation, which then counts for the item it belongs to
                    matches = evaluate(group: nested, at: nested.resultLevel, recursive: recursive).flatMap({ map($0, to: level == .any ? .item : level) })
                }
            }
            guard let matches else { continue }
            if let current = result {
                result = group.joinMode == .all ? current.intersection(matches) : current.union(matches)
            } else {
                result = matches
            }
        }
        return result
    }

    private func evaluate(condition: SearchCondition, at level: SearchResultLevel, recursive: Bool) -> Set<String>? {
        guard let searchOperator = SearchOperator(rawValue: condition.operator) else { return nil }
        let name = condition.name

        // Conditions made of other conditions
        if let parts = parts(of: name, operator: searchOperator) {
            let children = parts.map({ SearchNode.condition(SearchCondition(condition: $0, operator: condition.operator, value: condition.value)) })
            let group = SearchGroup(joinMode: searchOperator.isNegated ? .all : .any, resultLevel: .any, children: children)
            return evaluate(group: group, at: level, recursive: recursive)
        }

        let definition = SearchConditionDefinition.definition(for: name)
        guard let positive = positiveMatches(name: name, operator: searchOperator.positive, value: condition.value, recursive: recursive) else { return nil }

        if level == .any {
            if searchOperator.isNegated {
                // An annotation condition excludes the other items, and the other conditions exclude annotations
                var universe = universe(.any)
                if definition.level == .annotation {
                    universe = self.universe(.annotation)
                } else {
                    universe.subtract(self.universe(.annotation))
                }
                return universe.subtracting(positive)
            }
            if definition.level == .any && name == "tag" {
                // A tag of a child makes its parents match too
                return positive.union(positive.flatMap({ ancestors(of: $0) }))
            }
            return positive
        }

        let mapped = map(restrict(positive, to: definition.level), to: level)
        return searchOperator.isNegated ? universe(level).subtracting(mapped) : mapped
    }

    /// Conditions which stand for a group of other conditions.
    private func parts(of name: String, operator searchOperator: SearchOperator) -> [String]? {
        switch name {
        case "anyField":
            var parts = [Self.anyFieldValue, "tag", "creator"]
            if searchOperator.positive == .contains {
                parts.append(contentsOf: ["note", "annotationText", "annotationComment"])
            }
            return parts

        case "titleCreatorYear":
            return ["title", "publicationTitle", "shortTitle", "court", "year", "citationKey", "creator"]

        default:
            return nil
        }
    }

    /// Internal condition which matches the value of any field.
    private static let anyFieldValue = "_anyFieldValue"

    // MARK: - Levels

    private func ancestors(of key: String) -> [String] {
        var result: [String] = []
        var current = key
        while let parent = parents[current] {
            result.append(parent)
            current = parent
        }
        return result
    }

    private func topLevel(of key: String) -> String {
        return ancestors(of: key).last ?? key
    }

    private func childKeys(of key: String, kind: Kind) -> [String] {
        return (children[key] ?? []).filter({ kinds[$0] == kind })
    }

    /// The matches among the items a condition looks at.
    private func restrict(_ keys: Set<String>, to level: SearchConditionDefinition.Level) -> Set<String> {
        switch level {
        case .any:
            return keys

        case .item:
            return keys.intersection(universe(.item))

        case .itemOrAttachment:
            return keys.filter({ parents[$0] == nil || kinds[$0] == .attachment })

        case .attachment:
            return keys.intersection(universe(.attachment))

        case .note:
            return keys.intersection(universe(.note))

        case .annotation:
            return keys.intersection(universe(.annotation))
        }
    }

    /// The items of the given level which the given items are, belong to or contain.
    private func map(_ keys: Set<String>, to level: SearchResultLevel) -> Set<String> {
        var result: Set<String> = []
        for key in keys {
            switch level {
            case .any:
                result.insert(key)

            case .item:
                result.insert(topLevel(of: key))

            case .attachment:
                switch kinds[key] {
                case .attachment:
                    result.insert(key)

                case .annotation:
                    if let parent = parents[key], kinds[parent] == .attachment {
                        result.insert(parent)
                    }

                case .regular:
                    result.formUnion(childKeys(of: key, kind: .attachment))

                case .note, .none:
                    break
                }

            case .note:
                switch kinds[key] {
                case .note:
                    result.insert(key)

                case .regular:
                    result.formUnion(childKeys(of: key, kind: .note))

                case .attachment, .annotation, .none:
                    break
                }

            case .annotation:
                switch kinds[key] {
                case .annotation:
                    result.insert(key)

                case .attachment:
                    result.formUnion(childKeys(of: key, kind: .annotation))

                case .regular:
                    for attachment in childKeys(of: key, kind: .attachment) {
                        result.formUnion(childKeys(of: attachment, kind: .annotation))
                    }

                case .note, .none:
                    break
                }
            }
        }
        return result
    }

    // MARK: - Conditions

    /// Items of any level which match the condition with a positive operator, or `nil` when the condition can't be applied.
    private func positiveMatches(name: String, operator searchOperator: SearchOperator, value: String, recursive: Bool) -> Set<String>? {
        switch name {
        case "collection":
            guard database.objects(RCollection.self).uniqueObject(key: value, libraryId: libraryId) != nil else { return [] }
            let keys = recursive ? database.selfAndSubcollectionKeys(for: value, libraryId: libraryId) : [value]
            return self.keys(of: items.filter("any collections.key IN %@", keys))

        case "savedSearch":
            return savedSearchMatches(key: value)

        case "itemType":
            return keys(of: items.filter("rawType = %@", value))

        case "tag":
            switch searchOperator {
            case .is:
                return keys(of: items.filter("any tags.tag.name == %@", value))

            case .beginsWith where !value.isEmpty:
                return keys(of: items.filter("SUBQUERY(tags, $tag, $tag.tag.name BEGINSWITH[cd] %@).@count > 0", value))

            default:
                if value.isEmpty {
                    return keys(of: items.filter("tags.@count > 0"))
                }
                return keys(of: items.filter("SUBQUERY(tags, $tag, $tag.tag.name CONTAINS[cd] %@).@count > 0", value))
            }

        case "note":
            let notes = items.filter("rawType = %@", ItemTypes.note)
            return keys(of: value.isEmpty ? notes : notes.filter("htmlFreeContent CONTAINS[cd] %@", value))

        case "creator", "author", "editor", "bookAuthor":
            return creatorMatches(type: name == "creator" ? nil : name, operator: searchOperator, value: value)

        case "dateAdded", "dateModified", "lastRead":
            guard let predicate = datePredicate(keyPath: name, operator: searchOperator, value: value) else { return [] }
            var candidates = items
            if name == "lastRead" {
                candidates = candidates.filter("rawType = %@", ItemTypes.attachment)
            }
            return keys(of: candidates.filter(predicate))

        case "numTags", "numNotes", "numAttachments", "numAnnotations":
            return countMatches(name: name, operator: searchOperator, value: value)

        case "year":
            return dateFieldMatches(field: FieldKeys.Item.date, operator: searchOperator, value: value, yearOnly: true)

        case "key":
            return keys(of: items.filter(searchOperator == .beginsWith ? "key BEGINSWITH %@" : "key == %@", value))

        case "fulltextContent":
            // The app has no index of the text of attachments
            return []

        case "fileTypeID":
            guard let id = Int(value), let fileType = SearchConditionDefinition.fileTypes.first(where: { $0.id == id }) else { return [] }
            let mimePredicates = fileType.mimeTypes.map({ NSPredicate(format: "$field.value BEGINSWITH[c] %@", $0) })
            let mimeFormat = mimePredicates.map({ $0.predicateFormat }).joined(separator: " OR ")
            let predicate = NSPredicate(format: "SUBQUERY(fields, $field, $field.key == %@ AND (\(mimeFormat))).@count > 0", FieldKeys.Item.Attachment.contentType)
            return keys(of: items.filter("rawType = %@", ItemTypes.attachment).filter(predicate))

        case "attachmentStorageType":
            let linkModes = SearchConditionDefinition.storageTypes.first(where: { $0.value == value })?.linkModes.map({ $0.rawValue }) ?? []
            let predicate = NSPredicate(format: "SUBQUERY(fields, $field, $field.key == %@ AND $field.value IN %@).@count > 0", FieldKeys.Item.Attachment.linkMode, linkModes)
            return keys(of: items.filter("rawType = %@", ItemTypes.attachment).filter(predicate))

        case "annotationText", "annotationComment":
            let annotations = items.filter("rawType = %@", ItemTypes.annotation)
            return keys(of: annotations.filter(fieldPredicate(keys: [name], operator: searchOperator, value: value)))

        case "annotationType":
            return keys(of: items.filter("rawType = %@", ItemTypes.annotation).filter(fieldPredicate(keys: [name], operator: .is, value: value)))

        case "annotationColor":
            let predicate = NSPredicate(format: "SUBQUERY(fields, $field, $field.key == %@ AND $field.value ==[c] %@).@count > 0", name, value)
            return keys(of: items.filter("rawType = %@", ItemTypes.annotation).filter(predicate))

        case "annotationAuthor":
            guard let userId = Int(value) else { return [] }
            return keys(of: items.filter("rawType = %@ AND createdBy.identifier == %d", ItemTypes.annotation, userId))

        case Self.anyFieldValue:
            let comparison = valueComparison(for: searchOperator, value: value)
            let predicate = NSPredicate(
                format: "SUBQUERY(fields, $field, NOT $field.key IN %@ AND NOT $field.key BEGINSWITH %@ AND \(comparison.format)).@count > 0",
                argumentArray: [Self.nonDataFields, "annotation"] + comparison.arguments
            )
            return keys(of: items.filter("rawType != %@", ItemTypes.annotation).filter(predicate))

        default:
            if SearchConditionDefinition.specialNames.contains(name) || name.hasPrefix("quicksearch") {
                return nil
            }
            if ["itemTypeID", "tagID", "libraryID", "itemID", "collectionID", "savedSearchID", "tempTable"].contains(name) {
                // Conditions of desktop's own database or which a saved search doesn't keep
                return nil
            }
            return fieldMatches(field: name, operator: searchOperator, value: value)
        }
    }

    private func keys(of results: Results<RItem>) -> Set<String> {
        return Set(results.map({ $0.key }))
    }

    private func savedSearchMatches(key: String) -> Set<String>? {
        guard !evaluatedSearches.contains(key) else { return nil }
        guard let search = database.objects(RSearch.self).uniqueObject(key: key, libraryId: libraryId), !search.deleted else { return [] }
        let conditions = search.conditions.sorted(byKeyPath: "sortId").map({ SearchCondition(condition: $0.condition, operator: $0.operator, value: $0.value) })
        evaluatedSearches.insert(key)
        defer { evaluatedSearches.remove(key) }
        return matchingKeys(for: AdvancedSearch(conditions: Array(conditions)))
    }

    // MARK: - Fields

    /// The comparison of a field's value (`$field.value`) in a subquery, with the arguments of its format. The value is passed as an argument,
    /// not written into the format, since some characters (e.g. a line break) can't be written in a format string and make parsing it throw.
    private func valueComparison(for searchOperator: SearchOperator, value: String) -> (format: String, arguments: [Any]) {
        switch searchOperator {
        case .is:
            return ("$field.value == %@", [value])

        case .beginsWith where !value.isEmpty:
            return ("$field.value BEGINSWITH[cd] %@", [value])

        case .contains where !value.isEmpty:
            return ("$field.value CONTAINS[cd] %@", [value])

        default:
            // Any value, e.g. "contains" nothing
            return ("$field.value != %@", [""])
        }
    }

    private func fieldPredicate(keys: [String], operator searchOperator: SearchOperator, value: String) -> NSPredicate {
        let comparison = valueComparison(for: searchOperator, value: value)
        return NSPredicate(
            format: "SUBQUERY(fields, $field, ($field.key IN %@ OR $field.baseKey IN %@) AND \(comparison.format)).@count > 0",
            argumentArray: [keys, keys] + comparison.arguments
        )
    }

    private func fieldMatches(field: String, operator searchOperator: SearchOperator, value: String) -> Set<String> {
        if SearchConditionDefinition.dateFields.contains(field), searchOperator != .isNotEmpty {
            return dateFieldMatches(field: field, operator: searchOperator, value: value, yearOnly: false)
        }
        switch searchOperator {
        case .isLessThan, .isGreaterThan:
            guard let number = Int(value) else { return [] }
            var result: Set<String> = []
            for item in items.filter(fieldPredicate(keys: [field], operator: .isNotEmpty, value: "")) {
                guard let fieldValue = item.fields.first(where: { $0.key == field || $0.baseKey == field })?.value, let itemNumber = Int(fieldValue) else { continue }
                if searchOperator == .isLessThan ? itemNumber < number : itemNumber > number {
                    result.insert(item.key)
                }
            }
            return result

        default:
            return keys(of: items.filter(fieldPredicate(keys: [field], operator: searchOperator, value: value)))
        }
    }

    // MARK: - Creators

    private func creatorMatches(type: String?, operator searchOperator: SearchOperator, value: String) -> Set<String> {
        var candidates = items.filter("creators.@count > 0")
        if let type {
            candidates = candidates.filter("any creators.rawType == %@", type)
        }
        if searchOperator == .isNotEmpty || (searchOperator == .contains && value.isEmpty) {
            return keys(of: candidates)
        }
        var result: Set<String> = []
        for item in candidates {
            let matches = item.creators.contains(where: { creator in
                guard type == nil || creator.rawType == type else { return false }
                let fullName = creator.name.isEmpty ? (creator.firstName + " " + creator.lastName).trimmingCharacters(in: .whitespaces) : creator.name
                switch searchOperator {
                case .is:
                    return fullName == value

                case .beginsWith:
                    return fullName.range(of: value, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil

                default:
                    return fullName.range(of: value, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
            })
            if matches {
                result.insert(item.key)
            }
        }
        return result
    }

    // MARK: - Counts

    private func countMatches(name: String, operator searchOperator: SearchOperator, value: String) -> Set<String> {
        guard let number = Int(value) else { return [] }
        var result: Set<String> = []
        for item in items.filter("parent = nil") {
            let count: Int
            switch name {
            case "numTags":
                count = item.tags.count

            case "numNotes":
                count = childKeys(of: item.key, kind: .note).count

            case "numAttachments":
                count = childKeys(of: item.key, kind: .attachment).count

            default:
                let attachments = kinds[item.key] == .attachment ? [item.key] : childKeys(of: item.key, kind: .attachment)
                count = attachments.reduce(0, { $0 + childKeys(of: $1, kind: .annotation).count })
            }
            let matches: Bool
            switch searchOperator {
            case .isLessThan:
                matches = count < number

            case .isGreaterThan:
                matches = count > number

            default:
                matches = count == number
            }
            if matches {
                result.insert(item.key)
            }
        }
        return result
    }

    // MARK: - Dates

    /// A date of a condition's value, as SQL dates of desktop compare: "YYYY-MM-DD", with `filler` for parts which aren't given.
    private func sqlDate(fromValue value: String, filler: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces).lowercased()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let relative: [String: Int] = ["today": 0, "yesterday": -1, "tomorrow": 1]
        if let offset = relative[trimmed], let date = calendar.date(byAdding: .day, value: offset, to: today) {
            return Self.localDayFormatter.string(from: date)
        }
        guard let components = dateParser.parse(string: value), components.year > 0 || components.month > 0 || components.day > 0 else { return nil }
        let year = components.year > 0 ? String(format: "%04d", components.year) : String(repeating: filler, count: 4)
        let month = components.month > 0 ? String(format: "%02d", components.month) : String(repeating: filler, count: 2)
        let day = components.day > 0 ? String(format: "%02d", components.day) : String(repeating: filler, count: 2)
        return "\(year)-\(month)-\(day)"
    }

    /// The first day which "is in the last <value>" includes, for values like "3 days".
    private func firstDay(inTheLast value: String) -> Date? {
        let parts = value.split(separator: " ")
        guard let count = parts.first.flatMap({ Int($0) }) else { return nil }
        let unit: Calendar.Component
        switch parts.count > 1 ? String(parts[1]) : "days" {
        case "months":
            unit = .month

        case "years":
            unit = .year

        default:
            unit = .day
        }
        let calendar = Calendar.current
        guard let cutoff = calendar.date(byAdding: unit, value: -count, to: calendar.startOfDay(for: Date())) else { return nil }
        return calendar.date(byAdding: .day, value: 1, to: cutoff)
    }

    /// Range of local time a date value covers, e.g. the whole year for "2020".
    private func dateRange(fromValue value: String) -> (start: Date, end: Date)? {
        guard let sqlDate = sqlDate(fromValue: value, filler: "0") else { return nil }
        let parts = sqlDate.split(separator: "-").compactMap({ Int($0) })
        guard parts.count == 3, parts[0] > 0 else { return nil }
        let calendar = Calendar.current
        var components = DateComponents(year: parts[0], month: max(1, parts[1]), day: max(1, parts[2]))
        guard let start = calendar.date(from: components) else { return nil }
        let unit: Calendar.Component = parts[2] > 0 ? .day : (parts[1] > 0 ? .month : .year)
        components = DateComponents()
        components.setValue(1, for: unit)
        guard let end = calendar.date(byAdding: components, to: start) else { return nil }
        return (start, end)
    }

    /// Predicate on a date property, compared by local days as desktop does.
    private func datePredicate(keyPath: String, operator searchOperator: SearchOperator, value: String) -> NSPredicate? {
        switch searchOperator {
        case .isInTheLast:
            guard let start = firstDay(inTheLast: value) else { return nil }
            return NSPredicate(format: "\(keyPath) >= %@", start as NSDate)

        default:
            guard let range = dateRange(fromValue: value) else { return nil }
            switch searchOperator {
            case .isBefore:
                return NSPredicate(format: "\(keyPath) < %@", range.start as NSDate)

            case .isAfter:
                return NSPredicate(format: "\(keyPath) >= %@", range.end as NSDate)

            default:
                return NSPredicate(format: "\(keyPath) >= %@ AND \(keyPath) < %@", range.start as NSDate, range.end as NSDate)
            }
        }
    }

    private static let localDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let accessDateFormatters: [DateFormatter] = ["yyyy-MM-dd'T'HH:mm:ss'Z'", "yyyy-MM-dd HH:mm:ss"].map({ format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = format
        return formatter
    })

    /// The SQL date of a field's value: the local day of an access date, the parsed date of other date fields.
    private func sqlDate(ofField field: String, value: String) -> String? {
        if field == FieldKeys.Item.accessDate {
            for formatter in Self.accessDateFormatters {
                if let date = formatter.date(from: value) {
                    return Self.localDayFormatter.string(from: date)
                }
            }
            return nil
        }
        if let cached = parsedDates[value] {
            return cached
        }
        let components = dateParser.parse(string: value)
        let sqlDate = components.map({ String(format: "%04d-%02d-%02d", $0.year, $0.month, $0.day) })
        parsedDates[value] = sqlDate
        return sqlDate
    }

    /// Whether a date matches a pattern of `sqlDate(fromValue:filler:)` where "_" stands for any character, like SQL's LIKE.
    private func date(_ date: String, matches pattern: String) -> Bool {
        guard date.count == pattern.count else { return false }
        return zip(date, pattern).allSatisfy({ $1 == "_" || $0 == $1 })
    }

    private func dateFieldMatches(field: String, operator searchOperator: SearchOperator, value: String, yearOnly: Bool) -> Set<String> {
        let firstDay = searchOperator == .isInTheLast ? firstDay(inTheLast: value).map({ Self.localDayFormatter.string(from: $0) }) : nil
        let pattern: String?
        switch searchOperator {
        case .isBefore:
            pattern = sqlDate(fromValue: value, filler: "0")

        case .isInTheLast:
            pattern = firstDay

        default:
            pattern = yearOnly ? value : sqlDate(fromValue: value, filler: "_")
        }
        guard let pattern else { return [] }

        var result: Set<String> = []
        for item in items.filter(fieldPredicate(keys: [field], operator: .isNotEmpty, value: "")) {
            guard let fieldValue = item.fields.first(where: { $0.key == field || $0.baseKey == field })?.value,
                  let itemDate = sqlDate(ofField: field, value: fieldValue)
            else { continue }

            let matches: Bool
            if yearOnly {
                let year = String(itemDate.prefix(4))
                matches = searchOperator == .is ? year == pattern : year.contains(pattern)
            } else {
                switch searchOperator {
                case .isBefore:
                    matches = itemDate < pattern && itemDate > "0000-00-00"

                case .isAfter:
                    // "_" sorts after digits, so a date in the given year (or month) isn't after it
                    matches = itemDate > pattern

                case .isInTheLast:
                    matches = itemDate >= pattern

                default:
                    matches = date(itemDate, matches: pattern)
                }
            }
            if matches {
                result.insert(item.key)
            }
        }
        return result
    }
}
