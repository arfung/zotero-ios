//
//  TagFilterSearchSpec.swift
//  ZoteroTests
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import Nimble
import Quick
import RealmSwift

final class TagFilterSearchSpec: QuickSpec {
    override class func spec() {
        describe("searching the tag selector") {
            let names = ["Islam", "Islam and politics", "Islamic law", "Muslim world", "Democracy"]
            var viewModel: ViewModel<TagFilterActionHandler>!

            beforeEach {
                let config = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
                let handler = TagFilterActionHandler(dbStorage: RealmDbStorage(config: config))
                var state = TagFilterState(selectedTags: [], showAutomatic: true, displayAll: false)
                state.tags = names.map({ TagFilterState.FilterTag(tag: Tag(name: $0, color: ""), isActive: true) })
                viewModel = ViewModel(initialState: state, handler: handler)
            }

            func shownNames() -> [String] {
                return viewModel.state.tags.map({ $0.tag.name })
            }

            it("finds tags when a term replaces another without clearing the field") {
                viewModel.process(action: .search("Muslim"))
                expect(shownNames()).to(equal(["Muslim world"]))

                viewModel.process(action: .search("Islam"))
                expect(shownNames()).to(equal(["Islam", "Islam and politics", "Islamic law"]))
            }

            it("finds more tags when the term is shortened") {
                viewModel.process(action: .search("Islamic"))
                expect(shownNames()).to(equal(["Islamic law"]))

                viewModel.process(action: .search("Islam"))
                expect(shownNames()).to(equal(["Islam", "Islam and politics", "Islamic law"]))
            }

            it("narrows the results as the term is typed") {
                viewModel.process(action: .search("Isl"))
                viewModel.process(action: .search("Islam a"))
                expect(shownNames()).to(equal(["Islam and politics"]))
            }

            it("shows all tags again when the field is cleared") {
                viewModel.process(action: .search("Muslim"))
                viewModel.process(action: .search("Islam"))
                viewModel.process(action: .search(""))
                expect(shownNames()).to(equal(names))
                expect(viewModel.state.snapshot).to(beNil())
            }
        }
    }
}
