//
//  TagEditorModelTests.swift
//  CogAppTests
//
//  What the tag editor's Save writes: a batch merges only the fields the
//  user edited, and a field that merely lost focus — whose text SwiftUI
//  commits back unchanged — is not an edit. The title-loss regression:
//  files with per-track titles and no album, an album added and saved,
//  wiped every title, because the blank "Multiple values" title field
//  counted as changed once focus committed it.
//

import CogAudio
import XCTest

@MainActor
final class TagEditorModelTests: XCTestCase {
	private func source(_ name: String, tags: [String: Any]) -> TagEditorModel.Source {
		TagEditorModel.Source(file: URL(fileURLWithPath: "/tmp/tagedit/\(name).flac"),
		                      tags: tags, capabilities: [CogTagWriterWritable: true],
		                      showsArt: false, chapter: nil)
	}

	/// The reported failure: per-track titles, no album; the title field
	/// starts blank ("Multiple values"), focus commits that blank back
	/// unchanged as the user moves to the album field, and the save must
	/// still leave every file's title alone.
	func testBatchSaveLeavesUneditedDifferingTitlesAlone() {
		let model = TagEditorModel(sources: (1...3).map { source("\($0)", tags: ["title": ["Track \($0)"]]) })
		XCTAssertTrue(model.fields[.title]?.differs == true)
		// What SwiftUI's TextField does when focus leaves a field: writes
		// the binding with the text it shows, even unchanged.
		model.binding(for: .title).wrappedValue = model.fields[.title]?.text ?? ""
		model.binding(for: .album).wrappedValue = "Added Album"
		let saves = model.fileTags()
		XCTAssertEqual(saves.count, 3)
		for save in saves {
			XCTAssertFalse(save.replace)
			XCTAssertEqual(save.tags["album"] as? [String], ["Added Album"], save.url.lastPathComponent)
			XCTAssertNil(save.tags["title"], "the save erased the title of \(save.url.lastPathComponent)")
		}
	}

	/// A focus pass over a differing field, with nothing typed anywhere,
	/// is no change at all.
	func testFocusWithoutEditsWritesNothing() {
		let model = TagEditorModel(sources: (1...2).map { source("\($0)", tags: ["title": ["Track \($0)"], "artist": ["Artist \($0)"]]) })
		for field in [TagEditorModel.Field.title, .artist, .album] {
			model.binding(for: field).wrappedValue = model.fields[field]?.text ?? ""
		}
		XCTAssertFalse(model.hasChanges)
		XCTAssertTrue(model.fileTags().isEmpty)
	}

	/// Typing into a differing field and clearing it again is a deliberate
	/// erase, and still writes the empty value to every file.
	func testClearingADifferingFieldStillErasesIt() {
		let model = TagEditorModel(sources: (1...2).map { source("\($0)", tags: ["title": ["Track \($0)"]]) })
		model.binding(for: .title).wrappedValue = "Shared"
		model.binding(for: .title).wrappedValue = ""
		let saves = model.fileTags()
		XCTAssertEqual(saves.count, 2)
		for save in saves {
			XCTAssertEqual(save.tags["title"] as? [String], [], save.url.lastPathComponent)
		}
	}

	/// One file's repeated values survive a focus pass: the field goes
	/// back as the file had it, not collapsed to what the field shows.
	func testSingleFileKeepsRepeatedValuesThroughAFocusPass() {
		let model = TagEditorModel(sources: [source("one", tags: ["title": ["A", "B"], "album": ["Old"]])])
		model.binding(for: .title).wrappedValue = model.fields[.title]?.text ?? ""
		model.binding(for: .album).wrappedValue = "New"
		let saves = model.fileTags()
		XCTAssertEqual(saves.count, 1)
		XCTAssertTrue(saves[0].replace)
		XCTAssertEqual(saves[0].tags["title"] as? [String], ["A", "B"])
		XCTAssertEqual(saves[0].tags["album"] as? [String], ["New"])
	}
}