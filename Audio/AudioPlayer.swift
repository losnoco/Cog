//
//  AudioPlayer.swift
//  Cog
//
//  Created by Vincent Spader on 8/7/05.
//  Copyright 2005 Vincent Spader. All rights reserved.
//

import AudioUnit
import Foundation

// Playback runs in the engine (Audio/Engine). It reports back through
// PlaybackEngineHost, which this class turns into the delegate messages the
// playlist side has always received. The delegate is reached through the
// AudioPlayerDelegate protocol on the main thread, replacing the old
// NSInvocation forwarders.
@objc(AudioPlayer)
public class AudioPlayer: NSObject, PlaybackEngineHost {
	private var volumeLevel: Double = 0

	private var nextStream: URL?
	private var nextStreamUserInfo: Any?
	private var nextStreamRGInfo: [AnyHashable: Any]?

	private var previousUserInfo: Any? // Track currently last heard track for play counts

	private var delegateObj: AudioPlayerDelegate?

	private var engine: PlaybackEngine?

	@objc public var meteringEnabled = false {
		didSet {
			engine?.meteringEnabled = meteringEnabled
		}
	}

	public override init() {
		super.init()
		// Created at launch: a device a crash left held is put back now,
		// not on the first play.
		PlaybackEngine.recoverAbandonedExclusiveOutput()
	}

	// Typed, so that a delegate that only implements the methods, without
	// declaring the protocol, does not compile; cast from Any it would be
	// dropped, and hear nothing.
	@objc public func setDelegate(_ d: AudioPlayerDelegate?) {
		delegateObj = d
	}

	@objc public func delegate() -> Any? {
		return delegateObj
	}

	// Dispatch a delegate message on the main thread, running immediately when
	// already there (as performSelectorOnMainThread:waitUntilDone: does).
	private func sendDelegate(_ wait: Bool, _ block: @escaping (AudioPlayerDelegate) -> Void) {
		guard let d = delegateObj else { return }
		if Thread.isMainThread {
			block(d)
		} else if wait {
			DispatchQueue.main.sync { block(d) }
		} else {
			DispatchQueue.main.async { block(d) }
		}
	}

	@objc public func playBG(_ url: URL, withUserInfo userInfo: Any?, withRGInfo rgi: [AnyHashable: Any]?, startPaused paused: NSNumber?, andSeekTo time: NSNumber?) {
		objc_sync_enter(self)
		play(url, withUserInfo: userInfo, withRGInfo: rgi, startPaused: paused?.boolValue ?? false, andSeekTo: time?.doubleValue ?? 0)
		objc_sync_exit(self)
	}

	@objc public func play(_ url: URL, withUserInfo userInfo: Any?, withRGInfo rgi: [AnyHashable: Any]?, startPaused paused: Bool, andSeekTo time: Double) {
		NSLog("Opening file for playback: %@ at seek offset %f%@", url.absoluteString, time, paused ? ", starting paused" : "")

		if engine == nil {
			let e = PlaybackEngine()
			e.host = self
			e.meteringEnabled = meteringEnabled
			engine = e
		}
		engine?.volume = volumeLevel

		notifyStreamChanged(userInfo)
		previousUserInfo = userInfo

		if !(engine?.play(url, userInfo: userInfo, rgInfo: rgi, startPaused: paused, seekTo: time) ?? false) {
			NSLog("The audio engine could not open the output device")
			setError(true, forTrack: userInfo)
			engine = nil
			setPlaybackStatus(.stopped, waitUntilDone: true)
		}
	}

	@objc public func stop() {
		engine?.stop()
	}

	@objc public func pause() {
		engine?.pause()
	}

	@objc public func resume() {
		engine?.resume()
	}

	@objc(seekToTimeBG:)
	public func seek(toTimeBG time: NSNumber) {
		seek(toTime: time.doubleValue)
	}

	@objc(seekToTime:)
	public func seek(toTime time: Double) {
		engine?.seek(to: time)
		updatePosition(previousUserInfo)
	}

	@objc public func setVolume(_ v: Double) {
		volumeLevel = v
		engine?.volume = v
	}

	@objc public func volume() -> Double {
		return volumeLevel
	}

	@objc public func signalMetrics() -> SignalMetrics? {
		return engine?.signalMetrics()
	}

	// This is called by the delegate DURING a requestNextStream request.
	@objc public func setNextStream(_ url: URL?) {
		setNextStream(url, withUserInfo: nil, withRGInfo: nil)
	}

	@objc public func setNextStream(_ url: URL?, withUserInfo userInfo: Any?, withRGInfo rgi: [AnyHashable: Any]?) {
		nextStream = url
		nextStreamUserInfo = userInfo
		nextStreamRGInfo = rgi
	}

	// Called when the playlist changed before we actually started playing a requested stream. We will re-request.
	@objc public func resetNextStreams() {
		engine?.resetNextStreams()
	}

	private func updatePosition(_ userInfo: Any?) {
		sendDelegate(false) { $0.audioPlayer(self, updatePosition: userInfo) }
	}

	@objc public func setRGInfo(_ rgi: [AnyHashable: Any]?, forTrack userInfo: Any?) {
		guard let userInfo else { return }
		engine?.updateReplayGain(rgi, forTrack: userInfo)
		if (nextStreamUserInfo as AnyObject?) === (userInfo as AnyObject?) {
			nextStreamRGInfo = rgi
		}
	}

	@objc public func pushInfo(_ info: [AnyHashable: Any], toTrack userInfo: Any?) {
		sendDelegate(false) { $0.audioPlayer(self, pushInfo: info, toTrack: userInfo) }
	}

	private func reportPlayCountForTrack(_ userInfo: Any?) {
		sendDelegate(false) { $0.audioPlayer(self, reportPlayCountForTrack: userInfo) }
	}

	@objc public func amountPlayed() -> Double {
		return engine?.amountPlayed ?? 0
	}

	@objc public func setScrobbleThreshold(_ threshold: Double) {
		engine?.setScrobbleThreshold(threshold)
	}

	private func requestNextStream(_ userInfo: Any?) {
		sendDelegate(true) { $0.audioPlayer(self, willEndStream: userInfo) }
	}

	private func notifyStreamChanged(_ userInfo: Any?) {
		sendDelegate(true) { $0.audioPlayer(self, didBeginStream: userInfo) }
	}

	private func notifyPlaybackStopped(_ userInfo: Any?) {
		sendDelegate(false) { $0.audioPlayer(self, didStopNaturally: userInfo) }
	}

	private func reportScrobbleForTrack(_ userInfo: Any?) {
		sendDelegate(false) { $0.audioPlayer(self, reportScrobbleForTrack: userInfo) }
	}

	private func setPlaybackStatus(_ status: CogStatus, waitUntilDone wait: Bool) {
		sendDelegate(wait) { $0.audioPlayer(self, didChangeStatus: NSNumber(value: status.rawValue), userInfo: self.previousUserInfo) }
	}

	private func setError(_ status: Bool, forTrack userInfo: Any?) {
		sendDelegate(false) { $0.audioPlayer(self, setError: NSNumber(value: status), toTrack: userInfo) }
	}

	@objc public class func containerTypes() -> [Any] {
		guard let pc = PluginController.shared() else { return [] }
		return (pc.containers() as NSDictionary).allKeys
	}

	@objc public class func decoderTypes() -> [Any] {
		guard let pc = PluginController.shared() else { return [] }
		let types = NSMutableSet()
		types.addObjects(from: (pc.decodersByExtension() as NSDictionary).allKeys)
		types.addObjects(from: (pc.propertiesReadersByExtension() as NSDictionary).allKeys)
		return types.allObjects
	}

	@objc public class func fileTypes() -> [Any] {
		guard let pc = PluginController.shared() else { return [] }
		let types = NSMutableSet()
		types.addObjects(from: (pc.containers() as NSDictionary).allKeys)
		types.addObjects(from: (pc.decodersByExtension() as NSDictionary).allKeys)
		types.addObjects(from: (pc.metadataReaders() as NSDictionary).allKeys)
		types.addObjects(from: (pc.propertiesReadersByExtension() as NSDictionary).allKeys)
		return types.allObjects
	}

	@objc public class func schemes() -> [Any] {
		guard let pc = PluginController.shared() else { return [] }
		return (pc.sources() as NSDictionary).allKeys
	}

	@objc public func volumeUp(_ amount: Double) -> Double {
		let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
		let MAX_VOLUME = volumeLimit ? 100.0 : 800.0

		var newVolume = linearToLogarithmic(logarithmicToLinear(volumeLevel + amount, MAX_VOLUME), MAX_VOLUME)
		if newVolume > MAX_VOLUME {
			newVolume = MAX_VOLUME
		}

		setVolume(newVolume)

		// the playbackController needs to know the new volume, so it can update the
		// volumeSlider accordingly.
		return newVolume
	}

	@objc public func volumeDown(_ amount: Double) -> Double {
		let volumeLimit = UserDefaults.standard.bool(forKey: "volumeLimit")
		let MAX_VOLUME = volumeLimit ? 100.0 : 800.0

		let newVolume: Double
		if amount > volumeLevel {
			newVolume = 0.0
		} else {
			newVolume = linearToLogarithmic(logarithmicToLinear(volumeLevel - amount, MAX_VOLUME), MAX_VOLUME)
		}

		setVolume(newVolume)
		return newVolume
	}

	// MARK: - PlaybackEngineHost

	public func playbackEngineNextTrack(after userInfo: Any?) -> EngineTrack? {
		requestNextStream(userInfo)
		guard let nextStream else {
			return nil
		}
		return EngineTrack(url: nextStream, userInfo: nextStreamUserInfo, rgInfo: nextStreamRGInfo)
	}

	public func playbackEngineDidBeginTrack(_ userInfo: Any?) {
		previousUserInfo = userInfo
		notifyStreamChanged(userInfo)
	}

	public func playbackEngineDidChangeStatus(_ status: CogStatus, userInfo: Any?) {
		sendDelegate(true) { $0.audioPlayer(self, didChangeStatus: NSNumber(value: status.rawValue), userInfo: userInfo) }
	}

	public func playbackEngineDidStopNaturally(_ userInfo: Any?) {
		notifyPlaybackStopped(userInfo)
	}

	public func playbackEngineReportPlayCount(_ userInfo: Any?) {
		reportPlayCountForTrack(userInfo)
	}

	public func playbackEngineReportScrobble(_ userInfo: Any?) {
		reportScrobbleForTrack(userInfo)
	}

	public func playbackEnginePushInfo(_ info: [AnyHashable: Any], toTrack userInfo: Any?) {
		pushInfo(info, toTrack: userInfo)
	}

	public func playbackEngineSetError(_ error: Bool, forTrack userInfo: Any?) {
		setError(error, forTrack: userInfo)
	}

	public func playbackEngineBeginEqualizer(_ equalizer: CogEqualizer) {
		let ptr = unsafeBitCast(Unmanaged.passUnretained(equalizer as AnyObject).toOpaque(), to: AudioUnit.self)
		sendDelegate(true) { $0.audioPlayer(self, displayEqualizer: ptr) }
	}

	public func playbackEngineEndEqualizer(_ equalizer: CogEqualizer) {
		let ptr = unsafeBitCast(Unmanaged.passUnretained(equalizer as AnyObject).toOpaque(), to: AudioUnit.self)
		sendDelegate(true) { $0.audioPlayer(self, removeEqualizer: ptr) }
	}

	public func playbackEngineRestartAtCurrentPosition(_ userInfo: Any?) {
		sendDelegate(false) { $0.audioPlayer(self, restartPlaybackAtCurrentPosition: userInfo) }
	}

	public func playbackEngineOutputStatusDidChange(_ status: [AnyHashable: Any]?) {
		NotificationCenter.default.post(name: .CogAudioOutputStatusDidChange, object: self, userInfo: status)
	}
}
