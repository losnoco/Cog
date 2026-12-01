//
//  SpotlightWindowController.swift
//  Cog
//
//  Created by Matthew Grinshpun on 10/02/08.
//  Copyright 2008 Matthew Leon Grinshpun. All rights reserved.
//

import Cocoa
import Darwin
import ObjectiveC

// Minimum length of a search string (searching for very small strings gets ugly)
private let minimumSearchStringLength = 3

nonisolated(unsafe) private var playlistLoaderKey: UInt8 = 0
nonisolated(unsafe) private var playlistControllerKey: UInt8 = 0
nonisolated(unsafe) private var resultsViewKey: UInt8 = 0

/// The Spotlight panel: a SwiftUI window (SpotlightPanelView) around the
/// results table, which SpotlightPanel.xib keeps in AppKit with its array
/// controller. This runs the query that fills it.
@objc(SpotlightWindowController)
class SpotlightWindowController: NSWindowController, @preconcurrency NSMetadataQueryDelegate {
	// The nib connects these, then AppController calls -init again on the
	// loaded instance; a Swift re-init would reset stored outlets to nil.
	// Associated objects survive the re-init (the old ObjC ivars did).
	@IBOutlet var playlistLoader: PlaylistLoader? {
		get { objc_getAssociatedObject(self, &playlistLoaderKey) as? PlaylistLoader }
		set { objc_setAssociatedObject(self, &playlistLoaderKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
	}
	@IBOutlet var playlistController: NSArrayController! {
		get { objc_getAssociatedObject(self, &playlistControllerKey) as? NSArrayController }
		set { objc_setAssociatedObject(self, &playlistControllerKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
	}
	/// The results table and its scroll view, from SpotlightPanel.xib.
	@IBOutlet @objc dynamic var resultsView: NSScrollView? {
		get { objc_getAssociatedObject(self, &resultsViewKey) as? NSScrollView }
		set { objc_setAssociatedObject(self, &resultsViewKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
	}

	@objc var query = NSMetadataQuery()

	@objc dynamic var searchString: String? {
		didSet {
			if searchString != oldValue {
				performSearch()
			}
		}
	}

	private static let musicOnlyPredicate = NSPredicate(format: "kMDItemContentTypeTree=='public.audio'")

	// The xib's bindings use these transformers; register them once, before
	// the nib loads (the old +initialize).
	private static let registerTransformers: Void = {
		ValueTransformer.setValueTransformer(PausingQueryTransformer(), forName: NSValueTransformerName("PausingQueryTransformer"))
		ValueTransformer.setValueTransformer(AuthorToArtistTransformer(), forName: NSValueTransformerName("AuthorToArtistTransformer"))
		ValueTransformer.setValueTransformer(PathToURLTransformer(), forName: NSValueTransformerName("PathToURLTransformer"))
		ValueTransformer.setValueTransformer(StringToSearchScopeTransformer(), forName: NSValueTransformerName("StringToSearchScopeTransformer"))
	}()

	private func registerDefaults() {
		// The home folder by default. NSHomeDirectory() is the sandbox container's,
		// where there is no music to find.
		var homeDir = "~"
		if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
			homeDir = String(cString: dir)
		} else {
			homeDir = (homeDir as NSString).expandingTildeInPath
		}
		homeDir = URL(fileURLWithPath: homeDir, isDirectory: true).absoluteString
		UserDefaults.standard.register(defaults: ["spotlightSearchPath": homeDir])
	}

	override init(window: NSWindow?) {
		_ = SpotlightWindowController.registerTransformers
		super.init(window: window)
		query.delegate = self
		query.sortDescriptors = [
			NSSortDescriptor(key: "kMDItemAuthors", ascending: true, selector: Selector(("compareFirstString:"))),
			NSSortDescriptor(key: "kMDItemAlbum", ascending: true, selector: #selector(NSString.caseInsensitiveCompare(_:))),
			NSSortDescriptor(key: "kMDItemAudioTrackNumber", ascending: true, selector: Selector(("compareTrackNumbers:")))
		]

		// hook my query transformer up to me
		PausingQueryTransformer.setSearchController(self)

		registerDefaults()
	}

	required init?(coder: NSCoder) {
		_ = SpotlightWindowController.registerTransformers
		super.init(coder: coder)
	}

	convenience init() {
		// With a nib name, NSWindowController calls loadWindow for the window;
		// that loads the nib, which has only the results table, and makes the
		// window around it.
		self.init(windowNibName: "SpotlightPanel")
	}

	override func awakeFromNib() {
	}

	// The window is SwiftUI's; the nib holds only the results table, which it
	// hosts. NSWindowController's own would look for the window in the nib.
	override func loadWindow() {
		Bundle.main.loadNibNamed("SpotlightPanel", owner: self, topLevelObjects: nil)
		window = SpotlightPanel.makeWindow(controller: self)
	}

	/// The results, as the table shows them, for the panel to count.
	@objc var resultsController: NSArrayController {
		_ = window
		return playlistController
	}

	/// The folder the search looks in, kept in the "spotlightSearchPath" setting.
	@objc var searchFolder: URL {
		get {
			let string = UserDefaults.standard.string(forKey: "spotlightSearchPath")
			let url = string.flatMap { URL(string: $0) }
			return url ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
		}
		set {
			UserDefaults.standard.set(newValue.absoluteString, forKey: "spotlightSearchPath")
			performSearch()
		}
	}

	@IBAction func toggleWindow(_ sender: Any?) {
		if window?.isVisible == true {
			window?.orderOut(self)
		} else {
			showWindow(self)
		}
	}

	@objc func performSearch() {
		// Process the search string into a compound predicate. If nil is returned do nothing.
		guard let searchPredicate = processSearchString() else { return }

		// spotlightPredicate, which is what will finally be used for the spotlight search,
		// is the union of the (potentially) compound searchPredicate and the static
		// musicOnlyPredicate.
		let spotlightPredicate = NSCompoundPredicate(andPredicateWithSubpredicates: [SpotlightWindowController.musicOnlyPredicate, searchPredicate])

		// Only perform a new search if the predicate has changed or there is a new path.
		let folder = searchFolder
		if query.predicate != spotlightPredicate || (query.searchScopes as? [URL]) != [folder] {
			if query.isStarted {
				query.stop()
			}
			query.predicate = spotlightPredicate
			query.searchScopes = [folder]
			query.start()
		}
	}

	@objc func processSearchString() -> NSPredicate? {
		var subpredicates: [NSPredicate] = []

		let scanner = Scanner(string: searchString ?? "")
		while !scanner.isAtEnd {
			var exactString = false
			var scannedString: NSString?
			if scanner.scanUpTo(" ", into: &scannedString), let scanned = scannedString as String? {
				if scanned.count < minimumSearchStringLength { continue }

				// We use NSMutableString because this string will get abused a bit.
				let parsingString = NSMutableString(string: scanned)

				if parsingString.character(at: 0) == UInt16(UnicodeScalar("%").value) {
					if parsingString.length < (minimumSearchStringLength + 2) { continue }

					if parsingString.character(at: 2) == UInt16(UnicodeScalar("\"").value) {
						exactString = true
						// If the string does not end in a quotation mark and we're not at the end,
						// scan until we find one. Allows strings within quotation marks to include spaces.
						if parsingString.character(at: parsingString.length - 1) != UInt16(UnicodeScalar("\"").value) && !scanner.isAtEnd {
							var restOfString: NSString?
							scanner.scanUpTo("\"", into: &restOfString)
							parsingString.appendFormat(" %@", restOfString ?? "")
						} else if parsingString.character(at: parsingString.length - 1) == UInt16(UnicodeScalar("\"").value) {
							// pick off the quotation mark at the end
							parsingString.deleteCharacters(in: NSRange(location: parsingString.length - 1, length: 1))
						}
						// eliminate beginning quotation mark
						parsingString.deleteCharacters(in: NSRange(location: 2, length: 1))
					}

					let field = parsingString.character(at: 1)
					let value = parsingString.substring(from: 2)
					let key: String?
					switch field {
					case UInt16(UnicodeScalar("a").value): key = "kMDItemAuthors"
					case UInt16(UnicodeScalar("l").value): key = "kMDItemAlbum"
					case UInt16(UnicodeScalar("t").value): key = "kMDItemTitle"
					case UInt16(UnicodeScalar("g").value): key = "kMDItemMusicalGenre"
					case UInt16(UnicodeScalar("c").value): key = "kMDItemComment"
					default: key = nil
					}
					if let key {
						subpredicates.append(NSComparisonPredicate.predicate(forMdKey: key, with: value, exactString: exactString))
					}
				} else {
					let wildcardString = "*\(parsingString)*"
					let pred = NSPredicate(format: "(kMDItemTitle LIKE[cd] %@) OR (kMDItemAlbum LIKE[cd] %@) OR (kMDItemAuthors LIKE[cd] %@)", wildcardString, wildcardString, wildcardString)
					subpredicates.append(pred)
				}
			}
		}

		if subpredicates.isEmpty { return nil }
		if subpredicates.count == 1 { return subpredicates[0] }
		return NSCompoundPredicate(andPredicateWithSubpredicates: subpredicates)
	}

	@objc(searchForArtist:)
	func searchForArtist(_ artist: String) {
		showWindow(self)
		searchString = "%a\"\(artist)\""
	}

	@objc(searchForAlbum:)
	func searchForAlbum(_ album: String) {
		showWindow(self)
		searchString = "%l\"\(album)\""
	}

	@IBAction func addToPlaylist(_ sender: Any?) {
		query.disableUpdates()
		var tracks = playlistController.selectedObjects ?? []
		if tracks.isEmpty {
			tracks = (playlistController.arrangedObjects as? [Any]) ?? []
		}

		let loadEntryData: [String: Any] = [
			"entries": (tracks as NSArray).value(forKey: "url"),
			"sort": false,
			"origin": Int(URLOrigin.external.rawValue)
		]
		playlistLoader?.addURLs(inBackground: loadEntryData)
		query.enableUpdates()
	}

	// MARK: NSMetadataQuery delegate

	// replace the NSMetadataItem with a PlaylistEntry. NSMetadataQuery calls
	// this on its own queue, not the main actor.
	nonisolated func metadataQuery(_ query: NSMetadataQuery, replacementObjectForResultObject result: NSMetadataItem) -> Any {
		return SpotlightPlaylistEntry.playlistEntry(with: result) as Any
	}
}
