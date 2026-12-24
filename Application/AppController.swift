//
//  AppController.swift
//  Cog
//
//  Created by Vincent Spader on 3/6/05.
//  Copyright 2005 Vincent Spader. All rights reserved.
//

import Cocoa
import CogAudio
import class CogPlaylist.TrackTextFormats
import MASShortcut
import UniformTypeIdentifiers

#if COG_SPARKLE
import Sparkle
#endif

nonisolated(unsafe) private var consentLastEnabled = false
nonisolated(unsafe) private var appControllerKVOContext: UInt8 = 0

// AppleScript's player state codes, from Cog.sdef.
private let playerStatePlaying: OSType = 0x6B50_5350 // 'kPSP'
private let playerStatePaused: OSType = 0x6B50_5370 // 'kPSp'
private let playerStateStopped: OSType = 0x6B50_5353 // 'kPSS'

@MainActor
@objc(AppController)
class AppController: NSObject, @preconcurrency NSApplicationDelegate {
	@IBOutlet var currentEntryController: NSObjectController!
	@IBOutlet var playbackController: PlaybackController!
	@IBOutlet var playlistController: PlaylistController!
	@IBOutlet var playlistLoader: PlaylistLoader!
	@IBOutlet var mainWindow: NSWindow!
	@IBOutlet var miniWindow: NSWindow!
	@IBOutlet var miniPlusWindow: NSWindow!
	@IBOutlet var miniPlayerPlusWindowController: MiniPlayerPlusWindowController!
	@IBOutlet var playbackButtons: NSSegmentedControl!
	@IBOutlet var fileButton: NSButton!
	@IBOutlet var shuffleButton: NSButton!
	@IBOutlet var repeatButton: NSButton!
	@IBOutlet var randomizeButton: NSButton!
	@IBOutlet var totalTimeField: NSTextField!
	@IBOutlet var playlistView: PlaylistView!
	@IBOutlet var showIndexColumn: NSMenuItem!
	@IBOutlet var showTitleColumn: NSMenuItem!
	@IBOutlet var showAlbumArtistColumn: NSMenuItem!
	@IBOutlet var showArtistColumn: NSMenuItem!
	@IBOutlet var showAlbumColumn: NSMenuItem!
	@IBOutlet var showGenreColumn: NSMenuItem!
	@IBOutlet var showPlayCountColumn: NSMenuItem!
	@IBOutlet var showLengthColumn: NSMenuItem!
	@IBOutlet var showTrackColumn: NSMenuItem!
	@IBOutlet var showDateColumn: NSMenuItem!
	@IBOutlet var dockMenu: NSMenu!
	@IBOutlet var currentArtistItem: NSMenuItem!
	@IBOutlet var spotlightWindowController: NSWindowController!
	@IBOutlet var fileTreeViewController: FileTreeViewController!
	@IBOutlet var preferencesController: PreferencesController!
	@IBOutlet var infoButton: NSButton!
	@IBOutlet var infoButtonMini: NSButton!

	private var mainSplitViewController: MainSplitViewController!
	private var queue = OperationQueue()
	private var expandedNodes = NSMutableSet()
	private var _isFullToolbarStyle = false
	private var trackTextMetadataObserver: NSObjectProtocol?

	private var _miniMode = false
	private var _miniPlusMode = false
	private var _floatingMiniWindow = false

	private static let registerTransformers: Void = {
		ValueTransformer.setValueTransformer(StringToURLTransformer(), forName: NSValueTransformerName("StringToURLTransformer"))
		ValueTransformer.setValueTransformer(FontSizetoLineHeightTransformer(), forName: NSValueTransformerName("FontSizetoLineHeightTransformer"))
		ValueTransformer.setValueTransformer(MiniModeMenuTitleTransformer(), forName: NSValueTransformerName("MiniModeMenuTitleTransformer"))
		ValueTransformer.setValueTransformer(ColorToValueTransformer(), forName: NSValueTransformerName("ColorToValueTransformer"))
		ValueTransformer.setValueTransformer(TotalTimeTransformer(), forName: NSValueTransformerName("TotalTimeTransformer"))
		ValueTransformer.setValueTransformer(NumberHertzToStringTransformer(), forName: NSValueTransformerName("NumberHertzToStringTransformer"))
		PlaylistStore.registerTransformers()
	}()

	@objc override init() {
		_ = AppController.registerTransformers
		super.init()
		initDefaults()
	}

	// MARK: - Open / save

	@IBAction func openFiles(_ sender: Any?) {
		let p = NSOpenPanel()
		p.allowedContentTypes = ContentTypes.types(forExtensions: (playlistLoader.acceptableFileTypes() as? [String]) ?? [])
		p.canChooseDirectories = true
		p.allowsMultipleSelection = true
		p.resolvesAliases = true

		p.beginSheetModal(for: mainWindow) { result in
			if result == .OK {
				let loadEntryData: [String: Any] = ["entries": p.urls, "sort": true, "origin": Int(URLOrigin.external.rawValue)]
				self.playlistController.addURLs(inBackground: loadEntryData)
			} else {
				p.close()
			}
		}
	}

	private func savePlaylistBase(_ selection: Bool) {
		let p = NSSavePanel()
		p.allowedContentTypes = [UTType(filenameExtension: "m3u")!, UTType(filenameExtension: "pls")!]
		p.beginSheetModal(for: mainWindow) { result in
			if result == .OK {
				self.playlistLoader.save(p.url?.path, onlySelection: selection)
			} else {
				p.close()
			}
		}
	}

	@IBAction func savePlaylist(_ sender: Any?) {
		savePlaylistBase(false)
	}

	@IBAction func savePlaylistFromSelection(_ sender: Any?) {
		savePlaylistBase(true)
	}

	@IBAction func openURL(_ sender: Any?) {
		guard let p = OpenURLPanel.openURLPanel() as? OpenURLPanel else { return }
		p.beginSheet(with: mainWindow, delegate: self, didEnd: #selector(openURLPanelDidEnd(_:returnCode:contextInfo:)), contextInfo: nil)
	}

	@objc private func openURLPanelDidEnd(_ panel: OpenURLPanel, returnCode: Int, contextInfo: UnsafeMutableRawPointer?) {
		if returnCode == NSApplication.ModalResponse.OK.rawValue {
			let loadEntriesData: [String: Any] = ["entries": [panel.url()], "sort": false, "origin": Int(URLOrigin.external.rawValue)]
			playlistController.addURLs(inBackground: loadEntriesData)
		}
	}

	@objc var currentEntry: PlaylistEntry? {
		return playlistController.currentEntry
	}

	func application(_ sender: NSApplication, delegateHandlesKey key: String) -> Bool {
		return ["currentEntry", "playerState", "playerPosition", "soundVolume"].contains(key)
	}

	@objc var playerState: NSNumber {
		switch playbackController.playbackStatus {
		case .playing: return NSNumber(value: playerStatePlaying)
		case .paused: return NSNumber(value: playerStatePaused)
		default: return NSNumber(value: playerStateStopped)
		}
	}

	@objc var playerPosition: NSNumber {
		let status = playbackController.playbackStatus
		if status != .playing && status != .paused { return NSNumber(value: 0.0) }
		return NSNumber(value: playbackController.audioPlayer.amountPlayed())
	}

	@objc func setPlayerPosition(_ position: NSNumber) {
		let status = playbackController.playbackStatus
		guard let pe = playlistController.currentEntry else { return }
		if (status != .playing && status != .paused) || !playbackController.seekable { return }
		let length = pe.length.doubleValue
		var time = max(0.0, position.doubleValue)
		if length > 0 { time = min(time, length) }
		playbackController.seek(self, toTime: time)
	}

	@objc var soundVolume: NSNumber {
		return NSNumber(value: Int(lround(playbackController.volumeLevel())))
	}

	@objc func setSoundVolume(_ volume: NSNumber) {
		playbackController.setVolumeLevel(volume.doubleValue)
	}

	// MARK: - Awake

	override func awakeFromNib() {
		MainActor.assumeIsolated {
		// Large MIDI synth state used to live in the defaults; move it out.
		DispatchQueue.global(qos: .utility).async {
			MIDIPluginStateMigrate()
		}

		UserDefaults.standard.register(defaults: ["sentryConsented": false, "sentryAskedConsent": false, "sentryConsentVersion": 0, "trashAskedConsent": false])
		migrateSentryConsent()
		NSUserDefaultsController.shared.addObserver(self, forKeyPath: "values.sentryConsented", options: [.initial, .new], context: &appControllerKVOContext)
		// Light or dark whatever macOS uses, as Preferences > Appearance sets.
		NSUserDefaultsController.shared.addObserver(self, forKeyPath: "values.appAppearance", options: [.initial, .new], context: &appControllerKVOContext)

		#if COG_SPARKLE
		#if DEBUG
		SparkleBridge.sharedStandardUpdaterController().updater.automaticallyChecksForUpdates = false
		#endif
		SparkleBridge.sharedStandardUpdaterController().updater.updateCheckInterval = 3600
		#endif

		// Wrap the xib-defined window content in an NSSplitViewController so the
		// file tree becomes a native sidebar split view item.
		do {
			// Loading the nib grows the window past its saved frame by the
			// title bar and toolbar, so the frame is restored from the
			// defaults afterwards, not from the window. Nothing is saved in
			// between, so the resizes along the way don't overwrite it.
			let currentFrame = mainWindow.frame
			let autosaveName = mainWindow.frameAutosaveName
			mainWindow.setFrameAutosaveName("")
			let playlistRoot = mainWindow.contentView as! NSStackView
			mainWindow.contentView = NSView()

			PlaylistTabBar.install(in: playlistRoot, controller: playlistController)

			// The playlist column keeps the stack below the toolbar, so the scroll
			// view's automatic top inset is redundant. Its required margin would
			// conflict when the split view computes its fitting size against a
			// momentarily zero-height column, so disable it before the content swap.
			playlistView.enclosingScrollView?.automaticallyAdjustsContentInsets = false

			let contentViewController = NSViewController()
			contentViewController.view = PlaylistColumn(stack: playlistRoot)

			mainSplitViewController = MainSplitViewController()
			mainSplitViewController.setup(sidebarViewController: fileTreeViewController, contentViewController: MainActor.assumeIsolated { PaneManager.shared.dockViewController(withCenter: contentViewController) })
			mainWindow.styleMask.insert(.fullSizeContentView)
			mainWindow.contentViewController = mainSplitViewController
			// Setting contentViewController resizes the window.
			if !mainWindow.setFrameUsingName(autosaveName) {
				mainWindow.setFrame(currentFrame, display: false)
			}
			mainWindow.setFrameAutosaveName(autosaveName)
		}

		(totalTimeField.cell as? NSCell)?.backgroundStyle = .raised

		infoButton.toolTip = NSLocalizedString("InfoButtonTooltip", comment: "")
		infoButtonMini.toolTip = NSLocalizedString("InfoButtonTooltip", comment: "")
		shuffleButton.toolTip = NSLocalizedString("ShuffleButtonTooltip", comment: "")
		repeatButton.toolTip = NSLocalizedString("RepeatButtonTooltip", comment: "")
		randomizeButton.toolTip = NSLocalizedString("RandomizeButtonTooltip", comment: "")
		fileButton.toolTip = NSLocalizedString("FileButtonTooltip", comment: "")

		registerDefaultHotKeys()
		migrateHotKeys()
		registerHotKeys()

		spotlightWindowController?.window // force load

		playlistController.undoManager()?.disableUndoRegistration()
		let paths = NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .userDomainMask, true)
		let basePath = (paths.first! as NSString).appendingPathComponent("Cog")

		let resetPlaylistOnQuit = UserDefaults.standard.bool(forKey: "resetPlaylistOnQuit")
		let dataStorePresent = playlistLoader.addDataStore()

		if !dataStorePresent && !resetPlaylistOnQuit {
			let fm = FileManager.default
			if fm.fileExists(atPath: (basePath as NSString).appendingPathComponent("Default.sqlite")) {
				playlistLoader.addDatabase()
			} else if fm.fileExists(atPath: (basePath as NSString).appendingPathComponent("Default.xml")) {
				playlistLoader.add(URL(fileURLWithPath: (basePath as NSString).appendingPathComponent("Default.xml")))
			} else if fm.fileExists(atPath: (basePath as NSString).appendingPathComponent("Default.m3u")) {
				playlistLoader.add(URL(fileURLWithPath: (basePath as NSString).appendingPathComponent("Default.m3u")))
			} else {
				NSLog("No playlist found, leaving it empty.")
			}
		}

		if SandboxBroker.shared() == nil {
			NSLog("Sandbox broker init failed.")
		}
		SandboxBroker.cleanupFolderAccess()

		playlistController.undoManager()?.enableUndoRegistration()

		let lastStatus = UserDefaults.standard.integer(forKey: "lastPlaybackStatus")
		if lastStatus != Int(CogStatus.stopped.rawValue) {
			let resumePlaybackOnStartup = UserDefaults.standard.bool(forKey: "resumePlaybackOnStartup")
			let hasUrlPredicate = NSPredicate(format: "urlString != nil && urlString != %@", "")
			let deletedPredicate = NSPredicate(format: "deLeted == NO || deLeted == nil")
			let currentPredicate = NSPredicate(format: "current == YES")
			let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [deletedPredicate, hasUrlPredicate, currentPredicate])

			let request = NSFetchRequest<NSManagedObject>(entityName: "PlaylistEntry")
			request.predicate = predicate

			if let results = try? playlistController.persistentContainer.viewContext.fetch(request), !results.isEmpty {
				if let pe = results[0] as? PlaylistEntry {
					if let playlist = pe.playlist { playlistController.show(playlist) }
					let row = playlistController.row(for: pe)
					if row != NSNotFound { playlistView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
					if resumePlaybackOnStartup {
						playbackController.playEntry(pe, startPaused: lastStatus == Int(CogStatus.paused.rawValue), andSeekTo: NSNumber(value: pe.currentPosition))
					} else {
						for case let entry as PlaylistEntry in results {
							entry.current = false
							entry.stopAfter = false
						}
						playlistController.commitPersistentStoreAsync()
						playlistView.reloadData()
					}
					if resumePlaybackOnStartup && results.count > 1 {
						for i in 1..<results.count {
							if let pe = results[i] as? PlaylistEntry { pe.current = false }
						}
						playlistController.commitPersistentStoreAsync()
					}
				}
			}
		}

		if UserDefaults.standard.bool(forKey: "miniPlusMode") {
			miniPlusMode = true
		} else {
			miniMode = UserDefaults.standard.bool(forKey: "miniMode")
		}

		setToolbarStyle(UserDefaults.standard.bool(forKey: "toolbarStyleFull"))
		floatingMiniWindow = UserDefaults.standard.bool(forKey: "floatingMiniWindow")

		_ = fileTreeViewController.view

		let outlineView = fileTreeViewController.outlineView
		mainSplitViewController.sidebarFirstResponder = outlineView
		mainSplitViewController.contentFirstResponder = playlistView
		NotificationCenter.default.addObserver(self, selector: #selector(nodeExpanded(_:)), name: NSOutlineView.itemDidExpandNotification, object: outlineView)
		NotificationCenter.default.addObserver(self, selector: #selector(nodeCollapsed(_:)), name: NSOutlineView.itemDidCollapseNotification, object: outlineView)

		NotificationCenter.default.addObserver(self, selector: #selector(updateDockMenu(_:)), name: Notification.Name("CogPlaybackDidBeginNotificiation"), object: nil)
		NotificationCenter.default.addObserver(self, selector: #selector(updateDockMenu(_:)), name: Notification.Name("CogPlaybackDidStopNotificiation"), object: nil)

		updateDockMenu(nil)

		if let expandedNodesArray = UserDefaults.standard.value(forKey: "fileTreeViewExpandedNodes") as? [Any] {
			expandedNodes = NSMutableSet(array: expandedNodesArray)
		} else {
			expandedNodes = NSMutableSet()
		}

		outlineView?.reloadData()
		if let outlineView {
			for i in 0..<outlineView.numberOfRows {
				if let pn = outlineView.item(atRow: i) as? PathNode {
					let str = pn.URL?.absoluteString ?? ""
					if expandedNodes.contains(str) {
						outlineView.expandItem(pn)
					}
				}
			}
		}

		addObserver(self, forKeyPath: "playlistController.currentEntry", options: [.initial, .new], context: &appControllerKVOContext)
		NSUserDefaultsController.shared.addObserver(self, forKeyPath: "values.trackTextFormats", options: .new, context: &appControllerKVOContext)

		RemoteControlObjCBootstrap.bootstrap()
		ListenBrainzScrobbler.shared.flush()
		}
	}

	// MARK: - KVO

	override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
		if context != &appControllerKVOContext { return }

		if keyPath == "values.sentryConsented" {
			let enabled = UserDefaults.standard.bool(forKey: "sentryConsented")
			if enabled != consentLastEnabled {
				if enabled {
					Telemetry.start()
				} else {
					Telemetry.stop()
				}
				consentLastEnabled = enabled
			}
		} else if keyPath == "values.appAppearance" {
			switch UserDefaults.standard.string(forKey: "appAppearance") {
			case "light":
				NSApp.appearance = NSAppearance(named: .aqua)
			case "dark":
				NSApp.appearance = NSAppearance(named: .darkAqua)
			default:
				NSApp.appearance = nil
			}
		} else if keyPath == "values.trackTextFormats" {
			DispatchQueue.main.async { [weak self] in self?.updateWindowTrackText() }
		} else if keyPath == "playlistController.currentEntry" {
			let entry = playlistController.currentEntry
			DispatchQueue.main.async { [weak self] in
				guard let self else { return }
				self.observeWindowTrackMetadata(self.playlistController.currentEntry)
				self.updateWindowTrackText()
			}

			if let albumArt = entry?.albumArt {
				let sizeX = 16.0, sizeY = 16.0
				let artSize = albumArt.size
				let maxDim = max(artSize.width, artSize.height)
				let ratioX = artSize.width / maxDim
				let ratioY = artSize.height / maxDim
				var posX = (maxDim - artSize.width) / 2.0
				var posY = (maxDim - artSize.height) / 2.0
				posX = posX * sizeX / maxDim
				posY = posY * sizeY / maxDim

				let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(sizeX * 2), pixelsHigh: Int(sizeY * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: NSColorSpace.sRGB)!
				rep.size = NSSize(width: sizeX, height: sizeY)
				NSGraphicsContext.saveGraphicsState()
				NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
				NSGraphicsContext.current?.imageInterpolation = .high
				albumArt.draw(in: NSRect(x: posX, y: posY, width: sizeX * ratioX, height: sizeY * ratioY), from: NSRect(x: 0, y: 0, width: artSize.width, height: artSize.height), operation: .sourceOver, fraction: 1.0)
				NSGraphicsContext.restoreGraphicsState()
				let newButtonImage = NSImage(size: NSSize(width: sizeX, height: sizeY))
				newButtonImage.addRepresentation(rep)

				infoButton.imageScaling = .scaleProportionallyUpOrDown
				infoButton.image = newButtonImage
				infoButtonMini.imageScaling = .scaleProportionallyUpOrDown
				infoButtonMini.image = newButtonImage
			} else {
				infoButton.imageScaling = .scaleNone
				infoButton.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
				infoButtonMini.imageScaling = .scaleNone
				infoButtonMini.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
			}
		} else if keyPath == "finished" {
			if let progress = object as? Progress, progress.isFinished {
				playbackController.progressOverall = nil
				NSApp.terminate(nil)
			}
		}
	}

	private func observeWindowTrackMetadata(_ entry: PlaylistEntry?) {
		if let trackTextMetadataObserver {
			NotificationCenter.default.removeObserver(trackTextMetadataObserver)
		}
		trackTextMetadataObserver = entry.map { entry in
			NotificationCenter.default.addObserver(
				forName: Notification.Name("CogPlaylistEntryMetadataLoadedNotification"),
				object: entry,
				queue: nil
			) { [weak self] _ in
				DispatchQueue.main.async { [weak self] in self?.updateWindowTrackText() }
			}
		}
	}

	private func updateWindowTrackText() {
		let text = TrackTextFormats.saved.windowText(
			for: playlistController.currentEntry,
			appTitle: NSLocalizedString("CogTitle", comment: ""),
			combined: _isFullToolbarStyle
		)
		for window in [mainWindow, miniWindow].compactMap({ $0 }) {
			window.title = text.title
			window.subtitle = text.subtitle
		}
	}

	@objc private func nodeExpanded(_ notification: Notification) {
		if let node = notification.userInfo?["NSObject"] as? PathNode {
			expandedNodes.add(node.URL?.absoluteString ?? "")
		}
	}

	@objc private func nodeCollapsed(_ notification: Notification) {
		if let node = notification.userInfo?["NSObject"] as? PathNode {
			expandedNodes.remove(node.URL?.absoluteString ?? "")
		}
	}

	// MARK: - Terminate

	func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
		if let progressOverall = playbackController.progressOverall {
			progressOverall.addObserver(self, forKeyPath: "finished", options: [], context: &appControllerKVOContext)
			return .terminateLater
		} else {
			return .terminateNow
		}
	}

	func applicationWillTerminate(_ notification: Notification) {
		CogSetAppControllerShuttingDown(true)

		MainActor.assumeIsolated { RemoteControlObjCBootstrap.shutdown() }

		var currentStatus = playbackController.playbackStatus
		if currentStatus == .stopping { currentStatus = .stopped }
		playbackController.stop(self)
		UserDefaults.standard.set(Int(currentStatus.rawValue), forKey: "lastPlaybackStatus")

		let fm = FileManager.default
		let paths = NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .userDomainMask, true)
		let folder = (paths.first! as NSString).appendingPathComponent("Cog")
		if !fm.fileExists(atPath: folder) {
			try? fm.createDirectory(atPath: folder, withIntermediateDirectories: false)
		}

		playlistController.clearFilterPredicate(self)

		let artLeftovers = NSMutableDictionary(dictionary: (ArtworkStore.shared?.artworks ?? [:]))
		let moc = playlistController.persistentContainer.viewContext
		let resetPlaylistOnQuit = UserDefaults.standard.bool(forKey: "resetPlaylistOnQuit")

		if resetPlaylistOnQuit {
			for entityName in ["PlaylistEntry", "Playlist", "AlbumArtwork"] {
				let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
				if let results = try? moc.fetch(request) {
					for obj in results { moc.delete(obj) }
				}
			}
		} else {
			let allEntries = (try? moc.fetch(NSFetchRequest<NSManagedObject>(entityName: "PlaylistEntry"))) ?? []
			for case let pe as PlaylistEntry in allEntries {
				if pe.deLeted || pe.urlString == nil || pe.urlString == "" || pe.url == nil {
					moc.delete(pe)
					continue
				}
				if let artHash = pe.artHash, artLeftovers[artHash] != nil {
					artLeftovers.removeObject(forKey: artHash)
				}
			}
			for case let key as String in artLeftovers.allKeys {
				if let obj = artLeftovers[key] as? NSManagedObject { moc.delete(obj) }
			}
		}

		playlistController.commitPersistentStore()

		if SQLiteStore.databaseStarted() {
			SQLiteStore.shared().shutdown()
		}

		for fileName in ["Default.sqlite", "Default.xml", "Default.m3u"] {
			try? fm.removeItem(atPath: (folder as NSString).appendingPathComponent(fileName))
		}

		SandboxBroker.shared().shutdown()

		UserDefaults.standard.setValue(expandedNodes.allObjects, forKey: "fileTreeViewExpandedNodes")
		miniWindow.setContentSize(NSSize(width: miniWindow.frame.size.width, height: 1))
		miniWindow.saveFrame(usingName: "Mini Window")
	}

	func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
		if !flag { mainWindow.makeKeyAndOrderFront(self) }
		for win in NSApp.windows where win.isMiniaturized {
			win.deminiaturize(self)
		}
		return false
	}

	func application(_ sender: NSApplication, openFile filename: String) -> Bool {
		let urls = [URL(fileURLWithPath: filename)]
		let loadEntriesData: [String: Any] = ["entries": urls, "sort": false, "origin": Int(URLOrigin.external.rawValue)]
		playlistController.addURLs(inBackground: loadEntriesData)
		return true
	}

	func application(_ sender: NSApplication, openFiles filenames: [String]) {
		var urls: [URL] = []
		for filename in filenames {
			var url: URL?
			if FileManager.default.fileExists(atPath: filename) {
				url = URL(fileURLWithPath: filename)
			} else if filename.hasPrefix("/http/::") || filename.hasPrefix("/https/::") {
				// Stupid Carbon bodge for AppleScript
				let scanner = Scanner(string: filename)
				var method: NSString?, server: NSString?, path: NSString?
				if scanner.scanString("/", into: nil),
				   scanner.scanUpTo("/", into: &method),
				   scanner.scanString("/::", into: nil),
				   scanner.scanUpTo(":", into: &server),
				   scanner.scanString(":", into: nil) {
					scanner.scanUpToCharacters(from: .illegalCharacters, into: &path)
					let convertedServer = (server as String? ?? "").replacingOccurrences(of: "/", with: ":")
					let convertedPath = (path as String? ?? "").replacingOccurrences(of: ":", with: "/")
					url = URL(string: "\(method as String? ?? "")://\(convertedServer)/\(convertedPath)")
				}
			}
			if let url { urls.append(url) }
		}
		let loadEntriesData: [String: Any] = ["entries": urls, "sort": true, "origin": Int(URLOrigin.external.rawValue)]
		playlistController.addURLs(inBackground: loadEntriesData)
		sender.reply(toOpenOrPrint: .success)
	}

	#if COG_SPARKLE
	func applicationWillFinishLaunching(_ notification: Notification) {
		let appMenu = NSApp.mainMenu?.item(at: 0)?.submenu

		let updatesItem = NSMenuItem(title: NSLocalizedString("Check for Updates...", tableName: "Direct", comment: "Application menu item that checks for a new version."), action: #selector(checkForUpdates(_:)), keyEquivalent: "")
		updatesItem.target = self
		if #available(macOS 26, *) {
			updatesItem.image = NSImage(systemSymbolName: "arrow.trianglehead.2.counterclockwise.rotate.90", accessibilityDescription: nil)
		}
		appMenu?.insertItem(updatesItem, at: 2)

		let donateMenu = NSMenu(title: NSLocalizedString("Donate", tableName: "Direct", comment: "Application menu submenu of donation links."))
		donateMenu.autoenablesItems = false
		func addLink(_ title: String, _ action: Selector) {
			let item = donateMenu.addItem(withTitle: title, action: action, keyEquivalent: "")
			item.target = self
		}
		func addHeading(_ title: String) {
			let item = donateMenu.addItem(withTitle: title, action: nil, keyEquivalent: "")
			item.isEnabled = false
		}
		addLink("LiberaPay", #selector(openLiberapayPage(_:)))
		donateMenu.addItem(.separator())
		addHeading(NSLocalizedString("One time", tableName: "Direct", comment: "Donate submenu heading for one-off donation services."))
		addLink("PayPal", #selector(openPaypalPage(_:)))
		donateMenu.addItem(.separator())
		addHeading(NSLocalizedString("Recurring", tableName: "Direct", comment: "Donate submenu heading for subscription donation services."))
		addLink("Ko-fi", #selector(openKofiPage(_:)))
		addLink("Patreon", #selector(openPatreonPage(_:)))

		let donateItem = NSMenuItem(title: donateMenu.title, action: nil, keyEquivalent: "")
		donateItem.submenu = donateMenu
		let feedbackIndex = appMenu?.indexOfItem(withTarget: self, andAction: #selector(feedback(_:))) ?? -1
		appMenu?.insertItem(donateItem, at: feedbackIndex >= 0 ? feedbackIndex : (appMenu?.numberOfItems ?? 0))
	}

	@IBAction func openLiberapayPage(_ sender: Any?) {
		NSWorkspace.shared.open(URL(string: "https://liberapay.com/kode54")!)
	}

	@IBAction func openPaypalPage(_ sender: Any?) {
		NSWorkspace.shared.open(URL(string: "https://www.paypal.com/paypalme/kode54")!)
	}

	@IBAction func openKofiPage(_ sender: Any?) {
		NSWorkspace.shared.open(URL(string: "https://ko-fi.com/kode54")!)
	}

	@IBAction func openPatreonPage(_ sender: Any?) {
		NSWorkspace.shared.open(URL(string: "https://www.patreon.com/kode54")!)
	}

	@IBAction func checkForUpdates(_ sender: Any?) {
		SparkleBridge.sharedStandardUpdaterController().checkForUpdates(NSApp.delegate)
	}
	#endif

	@IBAction func privacyPolicy(_ sender: Any?) {
		NSWorkspace.shared.open(URL(string: NSLocalizedString("PrivacyPolicyURL", comment: "Privacy policy URL."))!)
	}

	@IBAction func feedback(_ sender: Any?) {
		let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
		let query = [
			URLQueryItem(name: "labels", value: "bug"),
			URLQueryItem(name: "template", value: "bug_report.md"),
			URLQueryItem(name: "title", value: "[Cog \(version)] ")
		]
		var components = URLComponents(string: "https://github.com/losnoco/Cog/issues/new")!
		components.queryItems = query
		NSWorkspace.shared.open(components.url!)
	}

	// MARK: - Defaults

	@objc func initDefaults() {
		var d: [String: Any] = [:]
		let fFontSize = NSFont.systemFontSize(for: .regular)
		d["fontSize"] = fFontSize
		d["openingFilesBehavior"] = "enqueueAndPlay"
		d["openingFilesAlteredBehavior"] = "enqueue"
		d["volumeScaling"] = "albumGainWithPeak"
		d["resampling"] = "cubic"
		d["lastPlaybackStatus"] = Int(CogStatus.stopped.rawValue)
		d["midiPlugin"] = "Spessa"
		d["midi.flavor"] = "default"
		d["resumePlaybackOnStartup"] = false
		d["resetPlaylistOnQuit"] = false
		d["tagEditorChapterRows"] = "ask"
		d["quitOnNaturalStop"] = false
		d["httpStreamingBufferSize"] = 0x40000
		d["enableLrclib"] = false
		d["lrclibUrl"] = "https://lrclib.net"
		d["trackInfoSource"] = "playback"
		d["spectrumFreqMode"] = false
		d["spectrumProjectionMode"] = true

		let colorToValueTransformer = ValueTransformer(forName: NSValueTransformerName("ColorToValueTransformer"))
		let barColor = colorToValueTransformer?.reverseTransformedValue(NSColor(srgbRed: 1.0, green: 0.5, blue: 0, alpha: 1.0))
		let dotColor = colorToValueTransformer?.reverseTransformedValue(NSColor(srgbRed: 1.0, green: 0, blue: 0, alpha: 1.0))

		d["spectrumSceneKit"] = true
		d["visualizerFrameRate"] = 30
		d["spectrumBarColor"] = barColor
		d["spectrumDotColor"] = dotColor
		d["projectMShuffle"] = true
		d["projectMPresetDuration"] = 30.0
		d["projectMPresetFolder"] = ""
		d["projectMSeizureWarningSuppressed"] = false
		d["projectMCrossfade"] = 3.0
		d["projectMHardCuts"] = false
		d["projectMHardCutThreshold"] = 2.0
		d["projectMDetail"] = 1
		d["projectMResolution"] = 1
		d["projectMFrameRate"] = 30
		d["projectMExcludedThemes"] = []
		d["projectMPresetLocked"] = false
		d["waveformVisualizerColor"] = barColor
		d["waveformVisualizerMode"] = "oscilloscope"
		d["waveformSeekBar"] = true
		d["waveformLogScale"] = false
		d["waveformRectified"] = true
		d["synthDefaultSeconds"] = 150.0
		d["synthDefaultFadeSeconds"] = 8.0
		d["synthDefaultLoopCount"] = 2
		d["synthSampleRate"] = 44100
		d["alwaysStopAfterCurrent"] = false
		d["stopWhenQueueEmpties"] = false
		d["showPlaylistTabs"] = true
		d["selectionFollowsPlayback"] = false
		d["boldPlayingTrack"] = true
		d["playlistSimpleLayout"] = false
		d["playlistSimpleLayoutArt"] = true
		d["playlistSimpleLayoutNumbering"] = "off"
		d[TrackTextFormats.defaultsKey] = Data()
		d["suspendOutputOnPause"] = true
		d["enableFading"] = true
		d["exclusiveIntegerOutput"] = false
		d["setDeviceVolumeTo100ForExclusiveOutput"] = false

		UserDefaults.standard.register(defaults: d)
		UserDefaults.standard.synchronize()

		if let oldMidiPlugin = UserDefaults.standard.string(forKey: "midi.plugin") {
			UserDefaults.standard.setValue(oldMidiPlugin, forKey: "midiPlugin")
			UserDefaults.standard.removeObject(forKey: "midi.plugin")
		}
		let midiPluginValue = UserDefaults.standard.string(forKey: "midiPlugin")
		if midiPluginValue == "FluidSynth" || midiPluginValue == "TinySF" {
			UserDefaults.standard.setValue("Spessa", forKey: "midiPlugin")
		}
		if let midiPlugin = UserDefaults.standard.string(forKey: "midiPlugin"), midiPlugin.count == 8, midiPlugin.suffix(4) == "appl" {
			UserDefaults.standard.set("Spessa", forKey: "midiPlugin")
		}
	}

	// MARK: - Hotkeys

	private func shortcutWithMigration(_ oldKeyCodePrefName: String, _ oldKeyModifierPrefName: String, _ newShortcutPrefName: String, _ newDefaultKeyCode: Int) -> MASShortcut {
		let defaultModifiers: NSEvent.ModifierFlags = [.control, .command]
		let defaults = UserDefaults.standard
		if defaults.object(forKey: oldKeyCodePrefName) != nil {
			let oldKeyCode = defaults.integer(forKey: oldKeyCodePrefName)
			let oldKeyModifiers = NSEvent.ModifierFlags(rawValue: UInt(defaults.integer(forKey: oldKeyModifierPrefName)))
			defaults.removeObject(forKey: oldKeyCodePrefName)
			defaults.removeObject(forKey: oldKeyModifierPrefName)
			return MASShortcut(keyCode: Int(oldKeyCode), modifierFlags: oldKeyModifiers)
		} else {
			return MASShortcut(keyCode: Int(newDefaultKeyCode), modifierFlags: defaultModifiers)
		}
	}

	private var shortcutDefaults: [String: Any] = [:]

	private func registerDefaultHotKeys() {
		let playShortcut = shortcutWithMigration("hotKeyPlayKeyCode", "hotKeyPlayModifiers", CogPlayShortcutKey, Int(kVK_ANSI_P))
		let nextShortcut = shortcutWithMigration("hotKeyNextKeyCode", "hotKeyNextModifiers", CogNextShortcutKey, Int(kVK_ANSI_N))
		let prevShortcut = shortcutWithMigration("hotKeyPreviousKeyCode", "hotKeyPreviousModifiers", CogPrevShortcutKey, Int(kVK_ANSI_R))
		let spamShortcut = MASShortcut(keyCode: Int(kVK_ANSI_C), modifierFlags: [.control, .command])
		let fadeShortcut = MASShortcut(keyCode: Int(kVK_ANSI_O), modifierFlags: [.control, .command])
		let seekBkwdShortcut = MASShortcut(keyCode: Int(kVK_LeftArrow), modifierFlags: [.control, .command])
		let seekFwdShortcut = MASShortcut(keyCode: Int(kVK_RightArrow), modifierFlags: [.control, .command])

		let transformer = MASDictionaryTransformer()
		let defaultShortcuts: [String: Any] = [
			CogPlayShortcutKey: transformer.reverseTransformedValue(playShortcut) as Any,
			CogNextShortcutKey: transformer.reverseTransformedValue(nextShortcut) as Any,
			CogPrevShortcutKey: transformer.reverseTransformedValue(prevShortcut) as Any,
			CogSpamShortcutKey: transformer.reverseTransformedValue(spamShortcut) as Any,
			CogFadeShortcutKey: transformer.reverseTransformedValue(fadeShortcut) as Any,
			CogSeekBackwardShortcutKey: transformer.reverseTransformedValue(seekBkwdShortcut) as Any,
			CogSeekForwardShortcutKey: transformer.reverseTransformedValue(seekFwdShortcut) as Any
		]
		shortcutDefaults = defaultShortcuts
		UserDefaults.standard.register(defaults: defaultShortcuts)
	}

	@IBAction func resetHotkeys(_ sender: Any?) {
		for (key, obj) in shortcutDefaults {
			UserDefaults.standard.set(obj, forKey: key)
		}
	}

	private func migrateHotKeys() {
		let inKeys = [CogPlayShortcutKeyV1, CogNextShortcutKeyV1, CogPrevShortcutKeyV1, CogSpamShortcutKeyV1, CogFadeShortcutKeyV1, CogSeekBackwardShortcutKeyV1, CogSeekForwardShortcutKeyV1]
		let outKeys = [CogPlayShortcutKey, CogNextShortcutKey, CogPrevShortcutKey, CogSpamShortcutKey, CogFadeShortcutKey, CogSeekBackwardShortcutKey, CogSeekForwardShortcutKey]
		for i in 0..<inKeys.count {
			if let value = UserDefaults.standard.object(forKey: inKeys[i]), !(value is NSNull) {
				UserDefaults.standard.set(value, forKey: outKeys[i])
				UserDefaults.standard.removeObject(forKey: inKeys[i])
			}
		}
	}

	@objc func registerHotKeys() {
		let binder = MASShortcutBinder.shared()
		binder?.bindShortcut(withDefaultsKey: CogPlayShortcutKey) { self.clickPlay() }
		binder?.bindShortcut(withDefaultsKey: CogNextShortcutKey) { self.clickNext() }
		binder?.bindShortcut(withDefaultsKey: CogPrevShortcutKey) { self.clickPrev() }
		binder?.bindShortcut(withDefaultsKey: CogSpamShortcutKey) { self.clickSpam() }
		binder?.bindShortcut(withDefaultsKey: CogFadeShortcutKey) { self.clickFade() }
		binder?.bindShortcut(withDefaultsKey: CogSeekBackwardShortcutKey) { self.clickSeekBack() }
		binder?.bindShortcut(withDefaultsKey: CogSeekForwardShortcutKey) { self.clickSeekForward() }
	}

	@objc func clickPlay() { playbackController.playPauseResume(self) }
	@objc func clickPause() { playbackController.pause(self) }
	@objc func clickStop() { playbackController.stop(self) }
	@objc func clickPrev() { playbackController.prev(nil) }
	@objc func clickNext() { playbackController.next(nil) }
	@objc func clickSpam() { playbackController.spam(nil) }
	@objc func clickFade() { playbackController.fade(nil) }
	@objc func clickSeek(_ position: TimeInterval) { playbackController.seek(self, toTime: position) }
	@objc func clickSeekBack() { playbackController.seekBackward(10.0) }
	@objc func clickSeekForward() { playbackController.seekForward(10.0) }

	// MARK: - Font / panes / mini

	@objc func changeFontSize(_ size: Float) {
		let fCurrentSize = UserDefaults.standard.float(forKey: "fontSize")
		UserDefaults.standard.set(NSNumber(value: fCurrentSize + size), forKey: "fontSize")
	}

	@IBAction func increaseFontSize(_ sender: Any?) { changeFontSize(1) }
	@IBAction func decreaseFontSize(_ sender: Any?) { changeFontSize(-1) }

	@IBAction func resetPaneLayout(_ sender: Any?) {
		PaneManager.shared.resetLayout()
	}

	@IBAction func toggleMiniMode(_ sender: Any?) { miniMode = !miniMode }
	@IBAction func toggleMiniPlusMode(_ sender: Any?) { miniPlusMode = !miniPlusMode }

	@objc var miniPlusMode: Bool {
		get { _miniPlusMode }
		set {
			_miniPlusMode = newValue
			UserDefaults.standard.set(_miniPlusMode, forKey: "miniPlusMode")
			if _miniPlusMode {
				_miniMode = false
				UserDefaults.standard.set(false, forKey: "miniMode")
				mainWindow.close()
				miniWindow.close()
				miniPlusWindow.makeKeyAndOrderFront(self)
			} else {
				miniPlusWindow.close()
				mainWindow.makeKeyAndOrderFront(self)
			}
		}
	}

	@objc var miniMode: Bool {
		get { _miniMode }
		set {
			_miniMode = newValue
			_miniPlusMode = false
			UserDefaults.standard.set(_miniMode, forKey: "miniMode")
			UserDefaults.standard.set(false, forKey: "miniPlusMode")
			miniPlusWindow.close()
			let windowToShow = _miniMode ? miniWindow! : mainWindow!
			let windowToHide = _miniMode ? mainWindow! : miniWindow!
			windowToHide.close()
			windowToShow.makeKeyAndOrderFront(self)
		}
	}

	@IBAction func toggleToolbarStyle(_ sender: Any?) {
		setToolbarStyle(!_isFullToolbarStyle)
	}

	private func setToolbarStyle(_ full: Bool) {
		_isFullToolbarStyle = full
		UserDefaults.standard.set(full, forKey: "toolbarStyleFull")
		let style: NSWindow.ToolbarStyle = full ? .expanded : .unified
		mainWindow.toolbarStyle = style
		miniWindow.toolbarStyle = style
		miniPlusWindow.toolbarStyle = style
		updateWindowTrackText()
		miniWindow.setContentSize(NSSize(width: miniWindow.frame.size.width, height: 0))
	}

	@objc var floatingMiniWindow: Bool {
		get { _floatingMiniWindow }
		set {
			_floatingMiniWindow = newValue
			UserDefaults.standard.set(newValue, forKey: "floatingMiniWindow")
			miniWindow.level = newValue ? .floating : .normal
		}
	}

	@objc private func updateDockMenu(_ notification: Notification?) {
		let pe = playlistController.currentEntry
		var hideItem = false
		if notification?.name == Notification.Name("CogPlaybackDidStopNotificiation") || pe == nil || pe?.artist == nil || pe?.artist == "" {
			hideItem = true
		}
		if hideItem && dockMenu.index(of: currentArtistItem) == 0 {
			dockMenu.removeItem(currentArtistItem)
		} else if !hideItem && dockMenu.index(of: currentArtistItem) < 0 {
			dockMenu.insertItem(currentArtistItem, at: 0)
		}
	}

	@objc var pathSuggesterEmpty: Bool {
		return playlistController.pathSuggesterEmpty()
	}

	@objc func showPathSuggester() {
		preferencesController.showPathSuggester(self)
	}

	@IBAction func showRubberbandSettings(_ sender: Any?) {
		preferencesController.showRubberbandSettings(sender)
	}

	@IBAction func showMusicAnalysisSettings(_ sender: Any?) {
		preferencesController.showMusicAnalysisSettings(sender)
	}

	@objc func selectTrack(_ sender: Any?) {
		guard let pe = sender as? PlaylistEntry else { return }
		let row = playlistController.row(for: pe)
		if row == NSNotFound { return }
		playlistView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
	}

	func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
		return true
	}
}
