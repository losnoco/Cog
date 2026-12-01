//
//  PlaylistView.swift
//  Cog
//
//  Created by Vincent Spader on 3/20/05.
//  Copyright 2005 Vincent Spader All rights reserved.
//

import Carbon
import Cocoa
import CogAudio
import Sentry

private let playlistSavedColumnsID = "Playlist Saved Columns v0"

@objc(PlaylistView)
class PlaylistView: NSTableView {
	@IBOutlet var playbackController: PlaybackController!
	@IBOutlet var playlistController: PlaylistController!
	@IBOutlet var playlistLoader: PlaylistLoader!

	private var headerContextMenu: NSMenu?
	nonisolated(unsafe) private var syncTimer: Timer?

	// What the last copy put on the pasteboard, to paste as copies while
	// the pasteboard still holds it, without loading the files again.
	private var copiedEntries: [PlaylistEntry]?
	private var copiedChangeCount: Int = 0

	// While the layout is simple: the columns it put away, in their order,
	// and what it changed of the table to show one full-width column.
	private var detailColumns: [NSTableColumn]?
	private var detailHeaderView: NSTableHeaderView?
	private var detailAutoresizingStyle: NSTableView.ColumnAutoresizingStyle = .noColumnAutoresizing
	private var detailRowHeight: CGFloat = 0

	private var _simpleLayout = false

	/// One full-width column of two-line rows, as the iOS app has it, instead
	/// of the columns; they come back as they were.
	@objc var simpleLayout: Bool {
		get { _simpleLayout }
		set {
			if newValue == _simpleLayout { return }

			if newValue {
				syncTimer?.invalidate()
				syncTimer = nil
				syncColumnState()

				_simpleLayout = true

				detailColumns = tableColumns
				detailHeaderView = headerView
				detailAutoresizingStyle = columnAutoresizingStyle

				for column in detailColumns ?? [] {
					removeTableColumn(column)
				}

				let column = NSTableColumn(identifier: SimplePlaylistCellView.identifier)
				column.resizingMask = .autoresizingMask
				column.isEditable = false
				column.minWidth = 100
				column.maxWidth = .greatestFiniteMagnitude
				// The table counts its rows by its columns' bindings, as the xib binds
				// each column to the playlist; this one too, or the table is empty.
				column.bind(.value, to: playlistController, withKeyPath: "arrangedObjects.title", options: nil)
				addTableColumn(column)

				headerView = nil
				columnAutoresizingStyle = .uniformColumnAutoresizingStyle
				sizeLastColumnToFit()

				detailRowHeight = rowHeight
				super.rowHeight = simpleRowHeight()
			} else {
				_simpleLayout = false

				super.rowHeight = detailRowHeight

				for column in tableColumns {
					column.unbind(.value)
					removeTableColumn(column)
				}
				for column in detailColumns ?? [] {
					addTableColumn(column)
				}
				detailColumns = nil

				columnAutoresizingStyle = detailAutoresizingStyle
				headerView = detailHeaderView
				detailHeaderView = nil

				// The header comes back without its menu otherwise.
				headerView?.menu = headerContextMenu
			}

			// The scroll view lays out its header again.
			enclosingScrollView?.tile()
		}
	}

	/// Whether this is the playlist's table, whose columns
	/// "Playlist Saved Columns v0" keeps.
	private func keepsPlaylistColumns() -> Bool {
		return autosaveName == "Playlist"
	}

	/// The playlist's columns as the setting has them, with any new ones.
	private func restorePlaylistColumns() {
		let defaultColumns: [[String: Any]] = [
			["id": "index", "width": 64, "hidden": false],
			["id": "status", "width": 20, "hidden": false],
			["id": "rating", "width": 116, "hidden": false],
			["id": "title", "width": 179, "hidden": false],
			["id": "albumartist", "width": 150, "hidden": true],
			["id": "artist", "width": 202, "hidden": false],
			["id": "composer", "width": 151, "hidden": true],
			["id": "album", "width": 202, "hidden": false],
			["id": "length", "width": 95, "hidden": false],
			["id": "date", "width": 95, "hidden": false],
			["id": "genre", "width": 114, "hidden": false],
			["id": "comment", "width": 151, "hidden": true],
			["id": "track", "width": 71, "hidden": false],
			["id": "playcount", "width": 71, "hidden": false],
			["id": "path", "width": 64, "hidden": true],
			["id": "filename", "width": 64, "hidden": true],
			["id": "codec", "width": 64, "hidden": true],
			["id": "samplerate", "width": 64, "hidden": true],
			["id": "bitspersample", "width": 64, "hidden": true],
			["id": "bitrate", "width": 64, "hidden": true]
		]

		UserDefaults.standard.register(defaults: [playlistSavedColumnsID: defaultColumns])
		UserDefaults.standard.removeObject(forKey: "NSTableView Columns v3 Playlist")
		UserDefaults.standard.removeObject(forKey: "NSTableView Sort Ordering v2 Playlist")
		UserDefaults.standard.removeObject(forKey: "NSTableView Supports v2 Playlist")

		let savedColumns = UserDefaults.standard.array(forKey: playlistSavedColumnsID) as? [[String: Any]] ?? []

		let defaultColumnList = defaultColumns.compactMap { $0["id"] as? String }
		let savedColumnList = savedColumns.compactMap { $0["id"] as? String }

		var updatedColumns: [[String: Any]] = []
		for column in savedColumns {
			if let id = column["id"] as? String, defaultColumnList.contains(id) {
				updatedColumns.append(column)
			}
		}
		for column in defaultColumns {
			if let id = column["id"] as? String, !savedColumnList.contains(id) {
				updatedColumns.append(column)
			}
		}

		UserDefaults.standard.set(updatedColumns, forKey: playlistSavedColumnsID)

		let columns = tableColumns
		let columnsList = columns.map { $0.identifier.rawValue }

		let oldColumns = tableColumns
		for column in oldColumns {
			removeTableColumn(column)
		}

		for column in updatedColumns {
			guard let columnID = column["id"] as? String,
			      let index = columnsList.firstIndex(of: columnID) else { continue }
			let tableColumn = columns[index]
			tableColumn.isHidden = (column["hidden"] as? NSNumber)?.boolValue ?? false
			tableColumn.width = CGFloat((column["width"] as? NSNumber)?.uintValue ?? 0)
			addTableColumn(tableColumn)
		}

		var visibleTableColumns = 0
		for col in tableColumns where !col.isHidden {
			visibleTableColumns += 1
		}

		if visibleTableColumns == 0 {
			// Reset to defaults
			let message = "Reset playlist columns to default"
			SentrySDK.capture(message: message)
			for col in tableColumns {
				removeTableColumn(col)
			}
			for col in oldColumns {
				addTableColumn(col)
			}
		}
	}

	override func awakeFromNib() {
		menu?.autoenablesItems = false

		// Configure bindings to scale font size and row height
		let s = NSControl.ControlSize.small
		let f = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: s))

		// The playlist keeps its columns in a setting of its own; other tables
		// of this class (the Spotlight panel's) let AppKit keep theirs, under
		// their own autosave names.
		if keepsPlaylistColumns() {
			autosaveTableColumns = false
			restorePlaylistColumns()
		} else {
			autosaveTableColumns = true
		}

		for col in tableColumns {
			(col.dataCell as? NSCell)?.controlSize = s
			(col.dataCell as? NSCell)?.font = f
		}

		verticalMotionCanBeginDrag = true

		// Set up header context menu
		let contextMenu = NSMenu(title: NSLocalizedString("PlaylistHeaderContextMenuTitle", comment: ""))
		headerContextMenu = contextMenu

		let sortDescriptor = NSSortDescriptor(key: "identifier", ascending: true)
		let sortedColumns = (tableColumns as NSArray).sortedArray(using: [sortDescriptor]) as? [NSTableColumn] ?? []

		var menuIndex = 0
		for col in sortedColumns {
			let title: String
			if col.identifier.rawValue == "status" {
				title = NSLocalizedString("PlaylistStatusColumn", comment: "")
			} else if col.identifier.rawValue == "index" {
				title = NSLocalizedString("PlaylistIndexColumn", comment: "")
			} else {
				title = col.headerCell.title ?? ""
			}

			let contextMenuItem = contextMenu.insertItem(withTitle: title, action: #selector(toggleColumn(_:)), keyEquivalent: "", at: menuIndex)
			contextMenuItem.target = self
			contextMenuItem.representedObject = col
			contextMenuItem.state = col.isHidden ? .off : .on

			menuIndex += 1
		}

		// This table's own changes only; another table's columns aren't the
		// playlist's to save.
		NotificationCenter.default.addObserver(self, selector: #selector(tableColumnsResized), name: NSTableView.columnDidResizeNotification, object: self)
		NotificationCenter.default.addObserver(self, selector: #selector(tableColumnsMoved), name: NSTableView.columnDidMoveNotification, object: self)

		headerView?.menu = headerContextMenu
	}

	deinit {
		NotificationCenter.default.removeObserver(self, name: NSTableView.columnDidResizeNotification, object: self)
		NotificationCenter.default.removeObserver(self, name: NSTableView.columnDidMoveNotification, object: self)
		syncTimer?.invalidate()
		syncTimer = nil
	}

	private func syncColumnState() {
		// AppKit keeps any other table's columns.
		if !keepsPlaylistColumns() { return }
		// The simple column isn't one to keep; the others keep what they were.
		if simpleLayout { return }

		var savedColumns: [[String: Any]] = []
		for col in tableColumns {
			savedColumns.append(["id": col.identifier.rawValue, "width": col.width, "hidden": col.isHidden])
		}
		UserDefaults.standard.set(savedColumns, forKey: playlistSavedColumnsID)
	}

	@objc private func tableShouldSyncTimer(_ timer: Timer) {
		syncTimer?.invalidate()
		syncTimer = nil
		syncColumnState()
	}

	private func tableShouldSync() {
		syncTimer?.invalidate()
		syncTimer = Timer.scheduledTimer(timeInterval: 0.5, target: self, selector: #selector(tableShouldSyncTimer(_:)), userInfo: nil, repeats: false)
	}

	@objc private func tableColumnsResized() {
		if simpleLayout { return }
		tableShouldSync()
	}

	@objc private func tableColumnsMoved() {
		if simpleLayout { return }
		tableShouldSync()
	}

	/// The simple layout's row height, at the font size setting.
	private func simpleRowHeight() -> CGFloat {
		let fontSize = UserDefaults.standard.float(forKey: "fontSize")
		return SimplePlaylistCellView.rowHeight(fontSize: CGFloat(fontSize))
	}

	// The xib binds the row height to the font size setting, for the columns;
	// the simple layout keeps its own, and the columns get theirs back.
	override var rowHeight: CGFloat {
		get { super.rowHeight }
		set {
			if simpleLayout {
				detailRowHeight = newValue
				super.rowHeight = simpleRowHeight()
			} else {
				super.rowHeight = newValue
			}
		}
	}

	@objc(toggleColumn:)
	func toggleColumn(_ sender: NSMenuItem) {
		if simpleLayout { return }
		guard let tc = sender.representedObject as? NSTableColumn else { return }

		if sender.state == .off {
			sender.state = .on
			tc.isHidden = false
		} else {
			sender.state = .off
			tc.isHidden = true
		}
		tableShouldSync()
	}

	override var acceptsFirstResponder: Bool { true }

	override func resignFirstResponder() -> Bool { true }

	override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

	override func mouseDown(with event: NSEvent) {
		super.mouseDown(with: event)

		if event.type == .leftMouseDown {
			if event.clickCount == 1 {
				let globalLocation = event.locationInWindow
				let localLocation = convert(globalLocation, from: nil)
				let clickedRow = row(at: localLocation)
				let clickedColumn = column(at: localLocation)

				if clickedRow != -1 && clickedColumn != -1 {
					if let cellView = view(atColumn: clickedColumn, row: clickedRow, makeIfNecessary: true) {
						let cellPoint = cellView.convert(localLocation, from: self)
						playlistController.tableView(self, didClickRow: clickedRow, column: clickedColumn, at: cellPoint)
					}
				}
			} else if event.clickCount == 2 && selectedRowIndexes.count == 1 {
				playbackController.play(self)
			}
		}
	}

	// enables right-click selection for "Show in Finder" contextual menu
	override func menu(for event: NSEvent) -> NSMenu? {
		// Find which row is under the cursor
		window?.makeFirstResponder(self)
		let menuPoint = convert(event.locationInWindow, from: nil)
		let iRow = row(at: menuPoint)
		let tableViewMenu = menu

		// Update the table selection before showing menu. Preserves the
		// selection if the row under the mouse is selected, otherwise selects
		// the row under the mouse.
		let currentRowIsSelected = iRow >= 0 && selectedRowIndexes.contains(iRow)
		if !currentRowIsSelected {
			if iRow == -1 {
				deselectAll(self)
			} else {
				selectRowIndexes(IndexSet(integer: iRow), byExtendingSelection: false)
			}
		}

		if numberOfSelectedRows <= 0, let tableViewMenu {
			// No rows are selected, so the table should be displayed with all items disabled
			for i in 0..<tableViewMenu.numberOfItems {
				guard let item = tableViewMenu.item(at: i) else { continue }
				// Sorting takes no selection; its items enable themselves.
				if item.hasSubmenu { continue }
				item.isEnabled = false
			}
		}

		return tableViewMenu
	}

	override func keyDown(with event: NSEvent) {
		let modifiersUsed = !event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty
		if modifiersUsed {
			super.keyDown(with: event)
			return
		}

		switch Int(event.keyCode) {
		case kVK_Space:
			playbackController.playPauseResume(self)
		case kVK_Escape:
			playlistController.clearFilterPredicate(self)
		case kVK_Delete, kVK_ForwardDelete:
			playlistController.remove(self)
		case kVK_LeftArrow:
			playbackController.eventSeekBackward(self)
		case kVK_RightArrow:
			playbackController.eventSeekForward(self)
		case kVK_Return:
			playbackController.play(self)
		default:
			super.keyDown(with: event)
		}
	}

	@objc(scrollToCurrentEntry:)
	func scrollToCurrentEntry(_ sender: Any?) {
		guard let pe = playlistController.currentEntry else { return }
		// To its playlist first, and out of a search that hides it.
		if let playlist = pe.playlist { playlistController.show(playlist) }
		if playlistController.row(for: pe) == NSNotFound { playlistController.clearFilterPredicate(self) }
		let row = playlistController.row(for: pe)
		if row == NSNotFound { return }
		scrollRowToVisible(row)
		selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
	}

	@objc(saveSelectionAsPlaylist:)
	func saveSelectionAsPlaylist(_ sender: Any?) {
		playlistController.saveSelectionAsPlaylist(sender)
	}

	@IBAction func undo(_ sender: Any?) {
		playlistController.undoManager()?.undo()
	}

	@IBAction func redo(_ sender: Any?) {
		playlistController.undoManager()?.redo()
	}

	@IBAction func copy(_ sender: Any?) {
		let pboard = NSPasteboard.general
		pboard.clearContents()

		let entries = ((playlistController.content as? NSArray) ?? []).objects(at: playlistController.selectionIndexes) as? [PlaylistEntry] ?? []
		let selectedURLs = entries.compactMap { $0.url }
		let fileSpams = entries.map { $0.indexedSpam }

		pboard.writeObjects([fileSpams.joined(separator: "\n") as NSString])

		if let data = try? NSKeyedArchiver.archivedData(withRootObject: selectedURLs, requiringSecureCoding: true) {
			pboard.setData(data, forType: NSPasteboard.PasteboardType(CogUrlsPboardType))
		}

		var tracks: [String: Any] = [:]
		for (i, url) in selectedURLs.enumerated() {
			tracks["\(i)"] = ["Location": url.absoluteString]
		}
		let itunesPlist: [String: Any] = ["Tracks": tracks]
		pboard.setPropertyList(itunesPlist, forType: NSPasteboard.PasteboardType(iTunesDropType))

		let filePaths = selectedURLs.filter { $0.isFileURL }
		if !filePaths.isEmpty {
			pboard.writeObjects(filePaths as [NSURL])
		}

		copiedEntries = entries
		copiedChangeCount = pboard.changeCount
	}

	// Copies of the entries the last copy put on the pasteboard, or nil when
	// something else has written to it since, or any of them has gone or is
	// still loading.
	private func copiesOfCopiedEntries(_ pboard: NSPasteboard) -> [PlaylistEntry]? {
		guard let copiedEntries, !copiedEntries.isEmpty, pboard.changeCount == copiedChangeCount else { return nil }
		for pe in copiedEntries {
			if pe.managedObjectContext == nil || pe.isDeleted || !pe.metadataLoaded { return nil }
		}
		return copiedEntries.map { $0.copyForPlaylist() }
	}

	@IBAction func cut(_ sender: Any?) {
		copy(sender)
		playlistController.remove(atArrangedObjectIndexes: playlistController.selectionIndexes)
		if playlistController.shuffle() != ShuffleMode.off { playlistController.resetShuffleList() }
	}

	@IBAction func paste(_ sender: Any?) {
		let supportedTypes = [NSPasteboard.PasteboardType(CogUrlsPboardType), NSPasteboard.PasteboardType.fileURL, NSPasteboard.PasteboardType(iTunesDropType)]
		let pboard = NSPasteboard.general

		// Our own copy or cut: the entries themselves, tags and all.
		if let copies = copiesOfCopiedEntries(pboard) {
			playlistController.clearFilterPredicate(self)
			let row = (playlistController.arrangedObjects as? [Any])?.count ?? 0
			playlistController.insert(contentsOf: copies, atArrangedObjectIndexes: IndexSet(integersIn: row..<(row + copies.count)))
			playbackController.playlistDidChange(playlistController)
			return
		}

		let bestType = pboard.availableType(from: supportedTypes)
		var acceptedURLs: [URL] = []

		// Get files from a file drawer drop
		if bestType == NSPasteboard.PasteboardType(CogUrlsPboardType) {
			if let data = pboard.data(forType: NSPasteboard.PasteboardType(CogUrlsPboardType)),
			   let urls = try? NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClass: NSURL.self, from: data) as? [URL] {
				acceptedURLs.append(contentsOf: urls)
			}
		}

		// Get files from a normal file drop (such as from Finder)
		if bestType == NSPasteboard.PasteboardType.fileURL {
			if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [:]) as? [URL] {
				acceptedURLs.append(contentsOf: urls)
			}
		}

		// Get files from an iTunes drop
		if bestType == NSPasteboard.PasteboardType(iTunesDropType) {
			if let itunesDict = pboard.propertyList(forType: NSPasteboard.PasteboardType(iTunesDropType)) as? [String: Any],
			   let tracks = itunesDict["Tracks"] as? [String: Any] {
				for case let trackInfo as [String: Any] in tracks.values {
					if let location = trackInfo["Location"] as? String, let url = URL(string: location) {
						acceptedURLs.append(url)
					}
				}
			}
		}

		if !acceptedURLs.isEmpty {
			let row = (playlistController.content as? NSArray)?.count ?? 0
			let loadEntriesData: [String: Any] = ["entries": acceptedURLs, "index": row, "sort": false, "origin": Int(URLOrigin.internal.rawValue)]
			playlistController.insertURLs(inBackground:loadEntriesData)
		}
	}

	@IBAction func delete(_ sender: Any?) {
		playlistController.remove(atArrangedObjectIndexes: playlistController.selectionIndexes)
	}

	override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
		let action = item.action

		if action == #selector(undo(_:)) {
			return playlistController.undoManager()?.canUndo ?? false
		}
		if action == #selector(redo(_:)) {
			return playlistController.undoManager()?.canRedo ?? false
		}
		if action == #selector(cut(_:)) || action == #selector(copy(_:)) || action == #selector(delete(_:)) {
			return playlistController.selectionIndexes.count != 0
		}
		if action == #selector(paste(_:)) {
			let pboard = NSPasteboard.general
			let supportedTypes = [NSPasteboard.PasteboardType(CogUrlsPboardType), NSPasteboard.PasteboardType.fileURL, NSPasteboard.PasteboardType(iTunesDropType)]
			return pboard.availableType(from: supportedTypes) != nil
		}
		if action == #selector(scrollToCurrentEntry(_:)) &&
			(playbackController.playbackStatus == CogStatus.stopped || playbackController.playbackStatus == CogStatus.stopping) {
			return false
		}
		if action == #selector(saveSelectionAsPlaylist(_:)) && playlistController.selectedObjects.isEmpty {
			return false
		}
		return super.validateUserInterfaceItem(item)
	}

	@objc(refreshTrack:)
	func refreshTrack(_ sender: Any?) {
		if let pe = sender as? PlaylistEntry {
			playlistController.reloadRows(forEntries: [pe] as NSArray)
		}
	}
}
