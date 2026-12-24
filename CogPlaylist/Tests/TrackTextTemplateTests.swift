@testable import CogPlaylist
import XCTest

final class TrackTextTemplateTests: XCTestCase {
	func testMissingFieldsHideTheSlotIncludingItsLiteralText() throws {
		let template = try TrackTextTemplate("Composer: {composer}")
		XCTAssertNil(template.render { _ in nil })
		XCTAssertNil(template.render { _ in "   " })
		XCTAssertEqual(template.render { _ in "  Pauline Oliveros  " }, "Composer: Pauline Oliveros")
	}

	func testLiteralTextAndEscapes() throws {
		XCTAssertEqual(try TrackTextTemplate("Live").render { _ in nil }, "Live")
		XCTAssertEqual(try TrackTextTemplate(#"\[{title}\]"#).render { _ in "Jóga" }, "[Jóga]")
		XCTAssertNil(try TrackTextTemplate("  ").render { _ in nil })
	}

	func testOptionalGroupsDropTheirLabelsAndSeparators() throws {
		let template = try TrackTextTemplate("[Track {track} · ]{title}")
		XCTAssertEqual(template.render { ["track": "2", "title": "Jóga"][$0] }, "Track 2 · Jóga")
		XCTAssertEqual(template.render { ["title": "Jóga"][$0] }, "Jóga")
		XCTAssertEqual(template.render { ["track": "2"][$0] }, "Track 2 ·")
		XCTAssertNil(try TrackTextTemplate("[{artist} – {album}]").render { ["artist": "Björk"][$0] })
		XCTAssertEqual(try TrackTextTemplate("[{title}[ ({album})]]").render { ["title": "Jóga"][$0] }, "Jóga")
	}

	func testJoinOmitsSeparatorsForMissingValues() throws {
		let template = try TrackTextTemplate(TrackTextSlot.secondary.defaultTemplate)
		XCTAssertEqual(template.render { ["artist": "Björk", "album": "Homogenic"][$0] }, "Björk – Homogenic")
		XCTAssertEqual(template.render { ["album": "Homogenic"][$0] }, "Homogenic")
		XCTAssertEqual(template.render { ["artist": "Björk"][$0] }, "Björk")
		XCTAssertNil(template.render { _ in nil })
		let smartQuotes = try TrackTextTemplate("{join(“ / ”, artist, album)}")
		XCTAssertEqual(smartQuotes.render { ["artist": "Björk", "album": "Homogenic"][$0] }, "Björk / Homogenic")
	}

	func testMalformedTemplatesAreRejected() {
		for source in ["{", "]", "[{album}", "{}", "{join(\" – \", )}", "{join(\" – \", artist}", "abc\\",
		               #"{raw("")}"#, "{raw(artist)}", #"{raw("artist", "album")}"#, #"{raw("artist"}"#] {
			XCTAssertThrowsError(try TrackTextTemplate(source), source)
		}
		XCTAssertThrowsError(try TrackTextTemplate(String(repeating: "[", count: 17) + "{title}" + String(repeating: "]", count: 17)))
	}

	func testRawTagsUseStoredValueWithoutDisplayFallbacks() throws {
		let store = try PlaylistStore(inMemory: true)
		let entry = PlaylistEntry(context: store.viewContext)
		entry.urlString = "file:///Music/Joga.flac"
		entry.setMetadata(["musicbrainz_trackid": "recording-id", "custom tag / extra": ["one", "two"],
		                   "discnumber": "1/2", "empty": "  "])
		XCTAssertEqual(try TrackTextTemplate(#"{raw("MUSICBRAINZ_TRACKID")}"#).render(for: entry), "recording-id")
		XCTAssertEqual(try TrackTextTemplate(#"{raw("custom tag / extra")}"#).render(for: entry), "one, two")
		XCTAssertEqual(try TrackTextTemplate(#"{disc} / {raw("discnumber")}"#).render(for: entry), "1 / 1/2")
		XCTAssertNil(try TrackTextTemplate(#"{raw("title")}"#).render(for: entry))
		XCTAssertNil(try TrackTextTemplate(#"Tag: {raw("empty")}"#).render(for: entry))
	}

	func testRawTagsWorkInOptionalGroupsAndJoins() throws {
		let store = try PlaylistStore(inMemory: true)
		let entry = PlaylistEntry(context: store.viewContext)
		entry.setMetadata(["title": "Jóga", "tag \"with quotes\"": "extra"])
		let group = try TrackTextTemplate(#"[ID {raw("missing")} · ]{title}"#)
		XCTAssertEqual(group.render(for: entry), "Jóga")
		let join = try TrackTextTemplate(#"{join(" – ", title, raw("missing"), raw("tag \"with quotes\""))}"#)
		XCTAssertEqual(join.render(for: entry), "Jóga – extra")
	}

	func testCopiedRawTagExpressionRoundTripsQuotesAndBackslashes() throws {
		for name in ["MUSICBRAINZ_TRACKID", #"custom "tag" \ path"#, #"tag {with} [brackets] and “curly quotes”"#] {
			let copied = TrackTextTemplate.rawTagExpression(for: name)
			let template = try TrackTextTemplate(copied)
			XCTAssertEqual(template.render { $0 == "tag:" + name ? "found" : nil }, "found")
		}
		XCTAssertEqual(TrackTextTemplate.rawTagExpression(for: "MUSICBRAINZ_TRACKID"), #"{raw("MUSICBRAINZ_TRACKID")}"#)
	}

	func testPlaylistDefaultsRefreshAsMetadataArrives() throws {
		let store = try PlaylistStore(inMemory: true)
		let entry = PlaylistEntry(context: store.viewContext)
		entry.urlString = "file:///Music/Joga.flac"
		let defaults = TrackTextFormats.compiled(Data())
		XCTAssertEqual(defaults.playlistRow(for: entry).primary, "Joga.flac")
		XCTAssertNil(defaults.playlistRow(for: entry).secondary)
		XCTAssertNil(defaults.playlistRow(for: entry).trailing)

		entry.setMetadata([
			"title": "Jóga", "artist": "Björk", "album": "Homogenic", "tracknumber": "2",
			"totalframes": 24_000, "samplerate": 48_000
		])
		let row = defaults.playlistRow(for: entry)
		XCTAssertEqual(row.primary, "Jóga")
		XCTAssertEqual(row.secondary, "Björk – Homogenic")
		XCTAssertEqual(row.trailing, "0:00")
		XCTAssertTrue(row.showsDefaultLength)
		XCTAssertEqual(try TrackTextTemplate("[Track {track}] {rawTitle}").render(for: entry), "Track 2 Jóga")

		let custom = TrackTextFormats.compiled(try TrackTextFormats.encode([
			"primary": "{rawTitle}", "secondary": "", "trailing": "{tag:my.custom.tag}"
		]))
		entry.setValue("title", fromString: "  ")
		entry.setValue("my.custom.tag", fromString: "Iceland")
		XCTAssertEqual(defaults.playlistRow(for: entry).primary, "Joga.flac")
		XCTAssertNil(custom.playlistRow(for: entry).primary)
		XCTAssertNil(custom.playlistRow(for: entry).secondary)
		XCTAssertEqual(custom.playlistRow(for: entry).trailing, "Iceland")
		XCTAssertFalse(custom.playlistRow(for: entry).showsDefaultLength)
	}

	func testStoredInvalidRuleFallsBackWithoutDroppingOtherRules() throws {
		let store = try PlaylistStore(inMemory: true)
		let entry = PlaylistEntry(context: store.viewContext)
		entry.setMetadata(["title": "Jóga"])
		let formats = TrackTextFormats.compiled(try TrackTextFormats.encode(["primary": "{", "secondary": "Live"]))
		XCTAssertEqual(formats.playlistRow(for: entry).primary, "Jóga")
		XCTAssertEqual(formats.playlistRow(for: entry).secondary, "Live")
	}

	func testWindowTextCombinesOnlyVisibleValues() throws {
		let store = try PlaylistStore(inMemory: true)
		let entry = PlaylistEntry(context: store.viewContext)
		entry.setMetadata(["title": "Jóga", "album": "Homogenic"])
		let defaults = TrackTextFormats.compiled(Data())
		let unified = defaults.windowText(for: entry, appTitle: "Cog", combined: false)
		XCTAssertEqual(unified.title, "Jóga")
		XCTAssertEqual(unified.subtitle, "Homogenic")
		let combined = defaults.windowText(for: entry, appTitle: "Cog", combined: true)
		XCTAssertEqual(combined.title, "Jóga — Homogenic")
		XCTAssertEqual(combined.subtitle, "")

		let subtitleOnly = TrackTextFormats.compiled(try TrackTextFormats.encode(["windowTitle": ""]))
		XCTAssertEqual(subtitleOnly.windowText(for: entry, appTitle: "Cog", combined: true).title, "Homogenic")
		XCTAssertEqual(subtitleOnly.windowText(for: entry, appTitle: "Cog", combined: false).title, "")
		XCTAssertEqual(subtitleOnly.windowText(for: entry, appTitle: "Cog", combined: false).subtitle, "Homogenic")
		entry.album = nil
		XCTAssertEqual(defaults.windowText(for: entry, appTitle: "Cog", combined: true).title, "Jóga")
		XCTAssertEqual(subtitleOnly.windowText(for: entry, appTitle: "Cog", combined: true).title, "Cog")
		XCTAssertEqual(defaults.windowText(for: nil, appTitle: "Cog", combined: false).title, "Cog")
	}
}
