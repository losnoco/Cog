//
//  PlaybackController.swift
//  Cog
//
//  Created by Vincent Spader on 3/6/05.
//  Copyright 2005 Vincent Spader. All rights reserved.
//

import AudioUnit
import AVFoundation
import Cocoa
import CogAudio
import MediaPlayer
import Sentry

// The entry is handed across threads as the Objective-C code always did; tell
// the concurrency checker to trust that, as elsewhere in the app.
extension PlaylistEntry: @unchecked Sendable {}

private let defaultSeek = 5.0
private let defaultVolumeUp = 5.0

nonisolated(unsafe) private var kVolumeDefaultContext: UInt8 = 0

// The main queue, unless already on the main thread.
private func dispatchAsyncOrReentrant(_ block: @escaping () -> Void) {
	if Thread.isMainThread {
		block()
	} else {
		RunLoop.main.perform(block)
	}
}

private class FadeTimerData {
	var originalVolume: Double = 0
	var interval: Int = 0
	var faded = false
}

@objc(PlaybackController)
class PlaybackController: NSObject, @preconcurrency AudioPlayerDelegate, @unchecked Sendable {
	@IBOutlet var appController: AppController!
	@IBOutlet var playlistController: PlaylistController!
	@IBOutlet var playlistView: PlaylistView!
	@IBOutlet var playlistLoader: PlaylistLoader!
	@IBOutlet var equalizerWindowController: EqualizerWindowController!
	@IBOutlet var volumeSlider: NSSlider!
	@IBOutlet var miniVolumeSlider: NSSlider!
	@IBOutlet var miniPlusVolumeSlider: NSSlider!
	@IBOutlet var outputDevices: NSArrayController!

	private var positionTimer: Timer?
	@objc let audioPlayer = AudioPlayer()

	@objc dynamic var playbackStatus: CogStatus = .stopped
	@objc dynamic var progressOverall: Progress?
	@objc var progressJob: Progress?
	@objc var progressMetadata: Progress?

	private var _eq: AudioUnit?

	private var _position: Double = 0
	private var lastPosition: Double = 0
	private var _seekable = false
	private var fading = false

	// Bumped by every play or stop, so a start deferred until an entry's
	// tags load is dropped if something else happened meanwhile.
	private var startToken: UInt = 0
	// The entry last handed to the player, and where it starts.
	private var startingEntry: PlaylistEntry?
	private var startingPosition: Double = 0

	@objc override init() {
		super.init()
		initDefaults()

		audioPlayer.setDelegate(self)
		playbackStatus = .stopped

		NotificationCenter.default.addObserver(self, selector: #selector(entryMetadataLoaded(_:)), name: Notification.Name("CogPlaylistEntryMetadataLoadedNotification"), object: nil)
		UserDefaults.standard.addObserver(self, forKeyPath: "volume", options: [], context: &kVolumeDefaultContext)
	}

	deinit {
		UserDefaults.standard.removeObserver(self, forKeyPath: "volume", context: &kVolumeDefaultContext)
		positionTimer?.invalidate()
	}

	@objc class func keyPathsForValuesAffectingSeekable() -> Set<String> {
		return ["playlistController.currentEntry", "playlistController.currentEntry.seekable"]
	}

	// A track can start before its tags have loaded, and so without its
	// ReplayGain; hand the gain to the player once they arrive.
	@objc private func entryMetadataLoaded(_ notification: Notification) {
		guard let pe = notification.object as? PlaylistEntry else { return }
		dispatchAsyncOrReentrant {
			if self.playbackStatus == .stopped { return }
			self.audioPlayer.setRGInfo(makeRGInfo(pe), forTrack: pe)
		}
	}

	override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
		if context != &kVolumeDefaultContext {
			super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
			return
		}
		DispatchQueue.main.async {
			let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
			let maxVolume = volumeLimit ? 100.0 : 800.0
			let volume = max(0.0, min(UserDefaults.standard.double(forKey: "volume"), maxVolume))
			// What the app itself just saved is already playing.
			if abs(volume - self.audioPlayer.volume()) < 1e-6 { return }
			self.audioPlayer.setVolume(volume)
			self.setVolumeControlsValue(logarithmicToLinear(volume, maxVolume))
		}
	}

	@objc func initDefaults() {
		let defaultsDictionary: [String: Any] = [
			"volume": 75.0, "pitch": 1.0, "tempo": 1.0, "speedLock": true,
			"GraphicEQenable": false, "GraphicEQpreset": -1, "GraphicEQtrackgenre": false,
			"volumeLimit": true, "volumeStep": 5.0, "volumeStepMode": "volume",
			"enableSpatialAudio": true, "enableHeadTracking": false, "enableHDCD": false,
			"rubberbandEngine": "varispeed", "rubberbandTransients": "crisp",
			"rubberbandDetector": "compound", "rubberbandPhase": "laminar",
			"rubberbandWindow": "standard", "rubberbandSmoothing": "off",
			"rubberbandFormant": "shifted", "rubberbandPitch": "highspeed",
			"rubberbandChannels": "apart"
		]
		UserDefaults.standard.register(defaults: defaultsDictionary)
	}

	private func snapSpeeds() {
		let pitch = UserDefaults.standard.double(forKey: "pitch")
		let tempo = UserDefaults.standard.double(forKey: "tempo")
		if abs(pitch - 1.0) < 1e-6 { UserDefaults.standard.set(1.0, forKey: "pitch") }
		if abs(tempo - 1.0) < 1e-6 { UserDefaults.standard.set(1.0, forKey: "tempo") }
	}

	override func awakeFromNib() {
		let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
		let maxVolume = volumeLimit ? 100.0 : 800.0
		let volume = UserDefaults.standard.double(forKey: "volume")
		setVolumeControlsValue(logarithmicToLinear(volume, maxVolume))
		audioPlayer.setVolume(volume)
		snapSpeeds()
		seekable = false
	}

	// MARK: - Play / pause / stop

	@IBAction func playPauseResume(_ sender: Any?) {
		if playbackStatus == .stopped || playbackStatus == .stopping {
			play(self)
		} else {
			pauseResume(self)
		}
		sendMetaData()
	}

	@IBAction func pauseResume(_ sender: Any?) {
		if playbackStatus == .paused {
			resume(self)
		} else {
			pause(self)
		}
	}

	@IBAction func pause(_ sender: Any?) {
		if !seekable {
			stop(sender)
			return
		}
		UserDefaults.standard.set(Int(CogStatus.paused.rawValue), forKey: "lastPlaybackStatus")
		audioPlayer.pause()
		playbackStatus = .paused
		sendMetaData()
	}

	@IBAction func resume(_ sender: Any?) {
		UserDefaults.standard.set(Int(CogStatus.playing.rawValue), forKey: "lastPlaybackStatus")
		audioPlayer.resume()
	}

	@IBAction func stop(_ sender: Any?) {
		startToken += 1
		UserDefaults.standard.set(Int(CogStatus.stopped.rawValue), forKey: "lastPlaybackStatus")
		audioPlayer(audioPlayer, removeEqualizer: _eq)
		audioPlayer.stop()
		sendMetaData()
	}

	@objc(playEntryAtIndex:) func playEntry(at i: Int) {
		playEntry(at: i, startPaused: false, andSeekTo: NSNumber(value: 0.0))
	}

	@objc(playEntryAtIndex:startPaused:) func playEntry(at i: Int, startPaused paused: Bool) {
		let pe = playlistController.entry(at: i)
		playEntry(pe, startPaused: paused, andSeekTo: NSNumber(value: 0.0))
	}

	@objc(playEntryAtIndex:startPaused:andSeekTo:) func playEntry(at i: Int, startPaused paused: Bool, andSeekTo offset: Any?) {
		let pe = playlistController.entry(at: i)
		playEntry(pe, startPaused: paused, andSeekTo: offset)
	}

	@IBAction func play(_ sender: Any?) {
		if playlistController.shuffle() != .off {
			let index = playlistView.selectedRow
			let pe = index != -1 ? playlistController.entry(at: index) : playlistController.firstEntryToPlay()
			if let pe { playEntry(pe) }
		} else {
			if playlistView.selectedRow == -1 {
				playlistView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
			}
			if playlistView.selectedRow > -1 {
				playEntry(at: Int(playlistView.selectedRow))
			}
		}
	}

	@objc func playEntry(_ pe: PlaylistEntry?) {
		playEntry(pe, startPaused: false, andSeekTo: NSNumber(value: 0.0))
	}

	@objc func playEntry(_ pe: PlaylistEntry?, startPaused paused: Bool) {
		playEntry(pe, startPaused: paused, andSeekTo: NSNumber(value: 0.0))
	}

	@objc func playEntry(_ pe: PlaylistEntry?, startPaused paused: Bool, andSeekTo offset: Any?) {
		guard let pe, let url = pe.url else {
			if playbackStatus != .stopped && playbackStatus != .stopping {
				stop(self)
			}
			pe?.error = true
			pe?.errorMessage = NSLocalizedString("ErrorMessageBadFile", comment: "")
			SentrySDK.capture(message: "Attempted to play a bad file with no URL: \(pe?.urlString ?? "")")
			return
		}

		// Not stopped first: the player moves to the new entry itself, in place
		// while playing, and keeps an output device it holds exclusively.
		positionTimer?.invalidate()
		positionTimer = nil

		playlistController.currentEntry = pe
		lastPosition = -10

		let startPosition = (offset as? NSNumber)?.doubleValue ?? 0
		if startPosition <= 0.0 {
			NotificationCenter.default.post(name: Notification.Name("CogPlaybackWillResetPositionNotification"), object: self)
		}
		position = startPosition

		var loadData = true
		let urlScheme = url.scheme ?? ""
		if urlScheme == "http" || urlScheme == "https" { loadData = false }

		if !pe.metadataLoaded && loadData {
			// Start once the tags are in: the ReplayGain and whether the track can
			// be resumed part-way come from them.
			let token = startToken + 1
			startToken = token
			var observer: NSObjectProtocol?
			let start: () -> Void = {
				if let observer {
					NotificationCenter.default.removeObserver(observer)
				}
				observer = nil
				if token != self.startToken { return }
				self.startToken += 1
				self.startPlayingEntry(pe, startPaused: paused, andSeekTo: offset)
			}
			observer = NotificationCenter.default.addObserver(forName: Notification.Name("CogPlaylistEntryMetadataLoadedNotification"), object: pe, queue: .main) { _ in
				start()
			}
			DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: start)

			playlistLoader.performSelector(inBackground: Selector(("loadInfoForEntries:")), with: [pe])
			return
		}

		startToken += 1
		startPlayingEntry(pe, startPaused: paused, andSeekTo: offset)
	}

	private func startPlayingEntry(_ pe: PlaylistEntry, startPaused paused: Bool, andSeekTo offset: Any?) {
		sendMetaData()

		let seekTime = pe.seekable ? ((offset as? NSNumber)?.doubleValue ?? 0) : 0.0
		startingEntry = pe
		startingPosition = seekTime

		// On the main run loop, not the main queue: stopping playback waits for
		// the feeder while turning the run loop.
		RunLoop.main.perform {
			self.audioPlayer.playBG(pe.url!, withUserInfo: pe, withRGInfo: makeRGInfo(pe), startPaused: NSNumber(value: paused), andSeekTo: NSNumber(value: seekTime))
		}
	}

	@IBAction func next(_ sender: Any?) {
		if !playlistController.next() { return }
		playEntry(playlistController.currentEntry)
	}

	@IBAction func prev(_ sender: Any?) {
		let pos = audioPlayer.amountPlayed()
		if pos < 5.0 {
			if !playlistController.prev() { return }
		}
		playEntry(playlistController.currentEntry)
	}

	@objc private func updatePosition(_ sender: Any?) {
		let pos = audioPlayer.amountPlayed()
		position = pos
		if !CogAppControllerShuttingDown() {
			playlistController.currentEntry?.currentPosition = pos
		}
	}

	// MARK: - Seek

	@IBAction func seek(_ sender: Any?) {
		guard let sender = sender as? NSObject, sender.responds(to: Selector(("doubleValue"))) else {
			NSLog("Someone sent [PlaybackController seek:] a non-seekbar object: %@", String(describing: sender))
			return
		}
		// doubleValue returns a scalar, so perform(_:)'s object return would be
		// garbage; read it boxed through KVC instead.
		let time = (sender.value(forKey: "doubleValue") as? NSNumber)?.doubleValue ?? 0
		seek(toTime: time)
	}

	@objc(seek:toTime:)
	func seek(_ sender: Any?, toTime position: TimeInterval) {
		seek(toTime: position)
	}

	private func seek(toTime time: Double) {
		lastPosition = -10
		RunLoop.main.perform {
			self.audioPlayer.seek(toTimeBG: NSNumber(value: time))
		}
		self.position = time
		if !CogAppControllerShuttingDown() {
			playlistController.currentEntry?.currentPosition = time
		}
	}

	@IBAction func jumpToTime(_ sender: Any?) {
		if playlistController.currentEntry == nil || !seekable {
			NSSound.beep()
			return
		}

		let alert = NSAlert()
		alert.messageText = NSLocalizedString("Jump to Time", comment: "Jump to Time prompt: title")
		alert.informativeText = NSLocalizedString("Enter a position in the playing track, as hours:minutes:seconds.", comment: "Jump to Time prompt: explanation")
		alert.addButton(withTitle: NSLocalizedString("Jump", comment: "Jump to Time prompt: the button that seeks"))
		alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))

		let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 22))
		field.stringValue = SecondsFormatter().string(for: NSNumber(value: position)) ?? ""
		field.alignment = .center
		field.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
		alert.accessoryView = field
		alert.window.initialFirstResponder = field

		let seek: (NSApplication.ModalResponse) -> Void = { response in
			if response != .alertFirstButtonReturn { return }
			let pe = self.playlistController.currentEntry
			let time = PlaybackController.seconds(fromTimeString: field.stringValue)
			let length = (pe?.length as? NSNumber)?.doubleValue ?? 0
			if pe == nil || !self.seekable || time < 0 || (length > 0 && time > length) {
				NSSound.beep()
				return
			}
			self.seek(toTime: time)
		}

		if let window = NSApp.mainWindow {
			alert.beginSheetModal(for: window, completionHandler: seek)
		} else {
			seek(alert.runModal())
		}
	}

	// Seconds, minutes:seconds or hours:minutes:seconds; -1 for anything else.
	@objc class func seconds(fromTimeString string: String) -> TimeInterval {
		let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
		let parts = trimmed.components(separatedBy: ":")
		if trimmed.isEmpty || parts.count > 3 { return -1 }

		let digits = CharacterSet(charactersIn: "0123456789")
		var seconds = 0.0
		for (i, part) in parts.enumerated() {
			let last = (i == parts.count - 1)
			var whole = part, fraction = ""
			if last, let mark = part.rangeOfCharacter(from: CharacterSet(charactersIn: ".,")) {
				whole = String(part[part.startIndex..<mark.lowerBound])
				fraction = String(part[mark.upperBound...])
			}
			if whole.isEmpty && fraction.isEmpty { return -1 }
			if whole.rangeOfCharacter(from: digits.inverted) != nil || fraction.rangeOfCharacter(from: digits.inverted) != nil { return -1 }
			let value = Double("\(whole.isEmpty ? "0" : whole).\(fraction.isEmpty ? "0" : fraction)") ?? 0
			seconds = seconds * 60.0 + value
		}
		return seconds
	}

	@IBAction func spam(_ sender: Any?) {
		if let pe = playlistController.currentEntry {
			let pboard = NSPasteboard.general
			pboard.clearContents()
			pboard.writeObjects([pe.spam as NSString])
		}
	}

	@IBAction func eventSeekForward(_ sender: Any?) {
		seekForward(defaultSeek)
	}

	@objc func seekForward(_ amount: Double) {
		if seekable {
			let seekTo = audioPlayer.amountPlayed() + amount
			if seekTo > ((playlistController.currentEntry?.length as? NSNumber)?.doubleValue ?? 0) {
				next(self)
			} else {
				lastPosition = -10
				RunLoop.main.perform { self.audioPlayer.seek(toTimeBG: NSNumber(value: seekTo)) }
				position = seekTo
			}
		}
	}

	@IBAction func eventSeekBackward(_ sender: Any?) {
		seekBackward(defaultSeek)
	}

	@objc func seekBackward(_ amount: Double) {
		if seekable {
			var seekTo = audioPlayer.amountPlayed() - amount
			if seekTo < 0 { seekTo = 0 }
			lastPosition = -10
			RunLoop.main.perform { self.audioPlayer.seek(toTimeBG: NSNumber(value: seekTo)) }
			position = seekTo
		}
	}

	// MARK: - Volume

	@IBAction func changeVolume(_ sender: Any?) {
		let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
		let maxVolume = volumeLimit ? 100.0 : 800.0
		// The volume sliders send this; read their position, as the
		// Objective-C [sender doubleValue] did.
		guard let value = (sender as? NSControl)?.doubleValue ?? (sender as? NSNumber)?.doubleValue else { return }
		setVolumeControlsValue(value)
		audioPlayer.setVolume(linearToLogarithmic(value, maxVolume))
		UserDefaults.standard.set(audioPlayer.volume(), forKey: "volume")
	}

	private func setVolumeControlsValue(_ value: Double) {
		volumeSlider.doubleValue = value
		miniVolumeSlider.doubleValue = value
		miniPlusVolumeSlider.doubleValue = value
	}

	@objc func volume() -> Double {
		let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
		let maxVolume = volumeLimit ? 100.0 : 800.0
		return logarithmicToLinear(audioPlayer.volume(), maxVolume)
	}

	@objc func setVolume(_ volume: Double) {
		let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
		let maxVolume = volumeLimit ? 100.0 : 800.0
		let v = max(0.0, min(volume, 100.0))
		audioPlayer.setVolume(linearToLogarithmic(v, maxVolume))
		setVolumeControlsValue(v)
		UserDefaults.standard.set(audioPlayer.volume(), forKey: "volume")
	}

	@objc func volumeLevel() -> Double {
		return audioPlayer.volume()
	}

	@objc func setVolumeLevel(_ level: Double) {
		let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
		let maxVolume = volumeLimit ? 100.0 : 800.0
		let l = max(0.0, min(level, maxVolume))
		audioPlayer.setVolume(l)
		setVolumeControlsValue(logarithmicToLinear(l, maxVolume))
		UserDefaults.standard.set(audioPlayer.volume(), forKey: "volume")
	}

	private func stepVolume(_ direction: Double) {
		let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
		let maxVolume = volumeLimit ? 100.0 : 800.0
		var step = UserDefaults.standard.double(forKey: "volumeStep")
		if step <= 0 { step = defaultVolumeUp }

		let newVolume: Double
		if UserDefaults.standard.string(forKey: "volumeStepMode") == "slider" {
			let travel = logarithmicToLinear(audioPlayer.volume(), maxVolume) + direction * step
			newVolume = linearToLogarithmic(max(0.0, min(travel, 100.0)), maxVolume)
			audioPlayer.setVolume(newVolume)
		} else {
			newVolume = direction > 0 ? audioPlayer.volumeUp(step) : audioPlayer.volumeDown(step)
		}
		setVolumeControlsValue(logarithmicToLinear(newVolume, maxVolume))
		UserDefaults.standard.set(audioPlayer.volume(), forKey: "volume")
	}

	@IBAction func volumeDown(_ sender: Any?) {
		stepVolume(-1)
	}

	@IBAction func volumeUp(_ sender: Any?) {
		stepVolume(1)
	}

	// MARK: - Fade

	@objc private func audioFadeDown(_ audioTimer: Timer) {
		guard let data = audioTimer.userInfo as? FadeTimerData else { return }
		let volume = audioPlayer.volume()
		let originalVolume = data.originalVolume
		let down = originalVolume / 10

		if volume > 0.0001 {
			audioPlayer.volumeDown(down)
		} else if !data.faded {
			data.faded = true
			data.interval = 3
			audioPlayer.pause()
		} else {
			data.interval -= 1
			if data.interval <= 0 {
				let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
				let maxVolume = volumeLimit ? 100.0 : 800.0
				audioPlayer.setVolume(originalVolume)
				setVolumeControlsValue(logarithmicToLinear(originalVolume, maxVolume))
				audioTimer.invalidate()
				fading = false
			}
		}
	}

	@objc private func audioFadeUp(_ audioTimer: Timer) {
		guard let data = audioTimer.userInfo as? FadeTimerData else { return }
		let volume = audioPlayer.volume()
		let originalVolume = data.originalVolume
		let up = originalVolume / 10

		if originalVolume - volume > 0.0001 {
			if volume + up > originalVolume {
				audioPlayer.volumeUp(originalVolume - volume)
			} else {
				audioPlayer.volumeUp(up)
			}
		} else {
			let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
			let maxVolume = volumeLimit ? 100.0 : 800.0
			audioPlayer.setVolume(originalVolume)
			setVolumeControlsValue(logarithmicToLinear(originalVolume, maxVolume))
			audioTimer.invalidate()
			fading = false
		}
	}

	@IBAction func fade(_ sender: Any?) {
		let time = 0.1
		if fading { return }
		fading = true

		let data = FadeTimerData()
		data.originalVolume = audioPlayer.volume()

		let fadeTimer: Timer
		if playbackStatus == .playing {
			fadeTimer = Timer(timeInterval: time, target: self, selector: #selector(audioFadeDown(_:)), userInfo: data, repeats: true)
			RunLoop.current.add(fadeTimer, forMode: .common)
		} else {
			audioPlayer.setVolume(0)
			fadeTimer = Timer(timeInterval: time, target: self, selector: #selector(audioFadeUp(_:)), userInfo: data, repeats: true)
			RunLoop.current.add(fadeTimer, forMode: .common)
			pauseResume(self)
		}
	}

	@objc class func isVarispeed() -> Bool {
		return UserDefaults.standard.string(forKey: "rubberbandEngine") == "varispeed"
	}

	// MARK: - Album skip

	@IBAction func skipToNextAlbum(_ sender: Any?) {
		var found = false
		guard let current = playlistController.currentEntry, let playlist = current.playlist else { return }
		let index = Int(current.index)
		let origAlbum = current.album
		let count = playlist.orderedEntries.count

		var pe: PlaylistEntry?
		var i = 1
		while i < count {
			pe = playlistController.playbackOrder.entry(at: index + i, in: playlist)
			if pe == nil { break }
			let curAlbum = pe?.album
			if curAlbum == nil {
				found = true
				break
			}
			if curAlbum?.caseInsensitiveCompare(origAlbum ?? "") != .orderedSame {
				found = true
				break
			}
			i += 1
		}
		if found { playEntry(pe) }
	}

	@IBAction func skipToPreviousAlbum(_ sender: Any?) {
		var found = false
		var foundAlbum = false
		guard let current = playlistController.currentEntry, let playlist = current.playlist else { return }
		let index = Int(current.index)
		var origAlbum = current.album
		let count = playlist.orderedEntries.count

		var i = 1
		while i < count {
			let pe = playlistController.playbackOrder.entry(at: index - i, in: playlist)
			if pe == nil { break }
			let curAlbum = pe?.album
			if curAlbum == nil {
				found = true
				break
			}
			if curAlbum?.caseInsensitiveCompare(origAlbum ?? "") != .orderedSame {
				if !foundAlbum {
					foundAlbum = true
					origAlbum = curAlbum
					i += 1
					continue
				} else {
					found = true
					break
				}
			}
			i += 1
		}

		if found || foundAlbum {
			if foundAlbum { i -= 1 }
			let pe = playlistController.playbackOrder.entry(at: index - i, in: playlist)
			if let pe { playEntry(pe) }
		}
	}

	// MARK: - AudioPlayerDelegate

	func audioPlayer(_ player: AudioPlayer, displayEqualizer equalizer: AudioUnit?) {
		if let _eq, _eq != equalizer {
			equalizerWindowController.setEQ(nil)
		}
		_eq = equalizer
		if let equalizer {
			let eq = Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(equalizer)).takeUnretainedValue() as! CogEqualizer
			equalizerLoadPreset(eq)
			equalizerWindowController.setEQ(UnsafeMutableRawPointer(equalizer))
		}
	}

	func audioPlayer(_ player: AudioPlayer, removeEqualizer equalizer: AudioUnit?) {
		if equalizer == _eq {
			equalizerWindowController.setEQ(nil)
			_eq = nil
		}
	}

	func audioPlayer(_ player: AudioPlayer, willEndStream userInfo: Any?) {
		let curEntry = userInfo as? PlaylistEntry
		var pe: PlaylistEntry?

		if curEntry?.stopAfter == true {
			pe = nil
		} else {
			pe = playlistController.getNextEntry(curEntry)
			if let pe, !pe.metadataLoaded {
				playlistLoader.performSelector(inBackground: Selector(("loadInfoForEntries:")), with: [pe])
			}
		}

		if let pe, pe.url != nil {
			player.setNextStream(pe.url, withUserInfo: pe, withRGInfo: makeRGInfo(pe))
		} else if let pe {
			SentrySDK.capture(message: "Invalid playlist entry reached")
			player.setNextStream(nil)
			pe.error = true
			pe.errorMessage = NSLocalizedString("ErrorMessageBadFile", comment: "")
		} else {
			player.setNextStream(nil)
		}
	}

	func audioPlayer(_ player: AudioPlayer, didBeginStream userInfo: Any?) {
		let pe = userInfo as? PlaylistEntry

		dispatchAsyncOrReentrant {
			let isSameEntry = pe != nil && pe == self.playlistController.currentEntry
			self.playlistController.currentEntry = pe
			self.sendMetaData()
			if let pe, let eq = self._eq {
				let eqObj = Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(eq)).takeUnretainedValue() as! CogEqualizer
				equalizerApplyGenre(eqObj, pe.genre ?? "")
			}
			self.lastPosition = -10
			let start = (pe != nil && pe == self.startingEntry) ? self.startingPosition : 0.0
			self.startingEntry = nil
			if !isSameEntry {
				NotificationCenter.default.post(name: Notification.Name("CogPlaybackWillResetPositionNotification"), object: self)
			}
			self.position = start
		}

		if let pe {
			NotificationCenter.default.post(name: Notification.Name("CogPlaybackDidBeginNotificiation"), object: pe)
			Telemetry.trackStarted(pe)
		}

		let duration = (pe?.length as? NSNumber)?.doubleValue ?? 0
		if duration >= 30.0 {
			player.setScrobbleThreshold(min(240.0, duration / 2.0))
		} else {
			player.setScrobbleThreshold(0)
		}
	}

	func audioPlayer(_ player: AudioPlayer, didChangeStatus status: Any?, userInfo: Any?) {
		let statusValue = (status as? NSNumber)?.intValue ?? 0
		let status = CogStatus(rawValue: Int(statusValue)) ?? .stopped

		if status == .stopped || status == .paused {
			positionTimer?.invalidate()
			positionTimer = nil

			if status == .stopped {
				NotificationCenter.default.post(name: Notification.Name("CogPlaybackWillResetPositionNotification"), object: self)
				position = 0
				seekable = false
				NotificationCenter.default.post(name: Notification.Name("CogPlaybackDidStopNotificiation"), object: nil)
			} else {
				NotificationCenter.default.post(name: Notification.Name("CogPlaybackDidPauseNotificiation"), object: nil)
			}
		} else if status == .playing {
			if positionTimer == nil {
				positionTimer = Timer(timeInterval: 0.2, target: self, selector: #selector(updatePosition(_:)), userInfo: nil, repeats: true)
				RunLoop.current.add(positionTimer!, forMode: .common)
			}
			NotificationCenter.default.post(name: Notification.Name("CogPlaybackDidResumeNotificiation"), object: nil)
		}

		if status == .stopped {
			playlistController.currentEntry = nil
			seekable = false
		} else {
			seekable = true
		}

		playbackStatus = status
		sendMetaData()
	}

	func audioPlayer(_ player: AudioPlayer, didStopNaturally userInfo: Any?) {
		if UserDefaults.standard.bool(forKey: "quitOnNaturalStop") {
			NSApp.terminate(nil)
		}
	}

	func audioPlayer(_ player: AudioPlayer, restartPlaybackAtCurrentPosition userInfo: Any?) {
		let pe = playlistController.currentEntry
		let paused = playbackStatus == .paused
		RunLoop.main.perform {
			guard let pe, let url = pe.url else { return }
			player.playBG(url, withUserInfo: pe, withRGInfo: makeRGInfo(pe), startPaused: NSNumber(value: paused), andSeekTo: NSNumber(value: pe.seekable ? pe.currentPosition : 0.0))
		}
	}

	@MainActor func audioPlayer(_ player: AudioPlayer, pushInfo info: [AnyHashable: Any], toTrack userInfo: Any?) {
		var pe = userInfo as? PlaylistEntry
		if pe == nil { pe = playlistController.currentEntry }
		pe?.setMetadata(info as? [String: Any])
		let entry = pe
		if let entry { playlistView.refreshTrack(entry) }
		dispatchAsyncOrReentrant {
			self.playlistController.currentEntry = entry
			self.sendMetaData()
			if let entry {
				NotificationCenter.default.post(name: Notification.Name("CogPlaybackDidBeginNotificiation"), object: entry)
			}
		}
	}

	func audioPlayer(_ player: AudioPlayer, reportPlayCountForTrack userInfo: Any?) {
		if let pe = userInfo as? PlaylistEntry {
			playlistController.updatePlayCount(forTrack: pe)
		}
	}

	func audioPlayer(_ player: AudioPlayer, reportScrobbleForTrack userInfo: Any?) {
		if let pe = userInfo as? PlaylistEntry {
			nonisolated(unsafe) let track = pe.audioScrobblerTrack
			AudioScrobbler.shared.scrobbleTrack(track)
			MainActor.assumeIsolated { ListenBrainzScrobbler.shared.scrobble(track) }
		}
	}

	func audioPlayer(_ player: AudioPlayer, updatePosition userInfo: Any?) {
		if let pe = userInfo as? PlaylistEntry, pe.current {
			updatePosition(userInfo)
		}
	}

	func audioPlayer(_ player: AudioPlayer, setError status: NSNumber, toTrack userInfo: Any?) {
		let pe = userInfo as? PlaylistEntry
		pe?.error = status.boolValue
		if status.boolValue, let pe {
			Telemetry.trackFailed(pe)
		}
	}

	@objc func playlistDidChange(_ p: PlaylistController) {
		audioPlayer.resetNextStreams()
	}

	// MARK: - Position / seekable / error

	@objc dynamic var position: Double {
		get { _position }
		set {
			_position = newValue
			if CogAppControllerShuttingDown() { return }
			playlistController.currentEntry?.currentPosition = newValue

			if newValue > lastPosition && (newValue - lastPosition) >= 10.0 {
				UserDefaults.standard.set(Int(CogStatus.playing.rawValue), forKey: "lastPlaybackStatus")
				sendMetaData()
				lastPosition = newValue
				playlistController.commitPersistentStoreAsync()
			}
		}
	}

	@objc dynamic var seekable: Bool {
		get { _seekable && (playlistController.currentEntry?.seekable ?? false) }
		set { _seekable = newValue }
	}

	@objc func isError() -> Bool {
		if let pe = playlistController.currentEntry, pe.error {
			return true
		}
		return false
	}

	// MARK: - Now playing

	@objc func sendMetaData() {
		let defaultCenter = MPNowPlayingInfoCenter.default()
		let entry = playlistController.currentEntry
		var songInfo: [String: Any] = [:]

		if let entry {
			if !entry.title.isEmpty { songInfo[MPMediaItemPropertyTitle] = entry.title }
			if let artist = entry.artist, !artist.isEmpty { songInfo[MPMediaItemPropertyArtist] = artist }
			if let album = entry.album, !album.isEmpty { songInfo[MPMediaItemPropertyAlbumTitle] = album }
			if let albumArt = entry.albumArt {
				let mpArtwork = MPMediaItemArtwork(boundsSize: CGSize(width: 500, height: 500)) { _ in albumArt }
				songInfo[MPMediaItemPropertyArtwork] = mpArtwork
			}
			if let genre = entry.genre, !genre.isEmpty { songInfo[MPMediaItemPropertyGenre] = genre }
			let year = Int(entry.year)
			if year != 0 {
				var components = DateComponents()
				components.era = 1
				components.year = year
				components.month = 1
				components.day = 1
				if let releaseYear = Calendar.current.date(from: components) {
					songInfo[MPMediaItemPropertyReleaseDate] = releaseYear
				}
			}
			songInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = entry.currentPosition
			songInfo[MPMediaItemPropertyPlaybackDuration] = entry.length
			songInfo[MPMediaItemPropertyPersistentID] = UInt64(bitPattern: Int64(entry.objectID.uriRepresentation().absoluteString.hash))

			let track = entry.audioScrobblerTrack
			AudioScrobbler.shared.updateNowPlaying(track)
			MainActor.assumeIsolated { ListenBrainzScrobbler.shared.updateNowPlaying(track) }
		}

		switch playbackStatus {
		case .playing: defaultCenter.playbackState = .playing
		case .paused: defaultCenter.playbackState = .paused
		default: defaultCenter.playbackState = .stopped
		}

		defaultCenter.nowPlayingInfo = songInfo
	}
}
