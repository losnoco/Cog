//
//  HLSDecoder.swift
//  HLS
//
//  Created by Claude on 2026-05-05.
//  Rewritten by Christopher Snowhill on 2026-05-06
//  Copyright 2026 __LoSnoCo__. All rights reserved.
//
//  CogDecoder for HTTP Live Streaming (.m3u8) playlists. Parses the
//  playlist, picks the highest-bandwidth variant from a master playlist
//  if needed, downloads segments via a background thread, and feeds the
//  concatenated bytes to the FFmpeg decoder for actual audio decode.
//

import CogAudio
import Foundation

private var kHLSDecoderContext = 0

@objc(HLSDecoder)
class HLSDecoder: NSObject, CogDecoder {
	private var source: CogSource?
	private var decoder: CogDecoder?

	private var playlist: HLSPlaylist?
	private var segmentManager: HLSSegmentManager?
	private var memorySource: HLSMemorySource?

	private var sourceURL: URL?

	private var isLiveStream = false
	private var observersAdded = false

	private var totalFrames = 0
	private var totalDuration: Double = 0

	private var pendingSkipFrames = 0 // discard this many frames after a seek

	private let stateLock = NSLock()

	deinit {
		close()
	}

	// MARK: - Plugin registration

	@objc class func fileTypes() -> [Any] {
		return ["m3u8", "m3u"]
	}

	@objc class func mimeTypes() -> [Any] {
		return ["application/vnd.apple.mpegurl",
		        "application/x-mpegurl",
		        "audio/mpegurl",
		        "audio/x-mpegurl"]
	}

	@objc class func priority() -> Float {
		// Higher than FFmpeg's 1.5 so .m3u8 is routed here. The legacy m3u
		// container plugin (priority 1.0) handles non-HLS m3u via fileTypes,
		// but HLS playlists are signaled by their content (#EXTM3U +
		// #EXT-X-* tags), so we still get first dibs on the extension here
		// and fall back gracefully if the playlist isn't a real HLS one.
		return 16.0
	}

	@objc class func fileTypeAssociations() -> [Any] {
		return [["HTTP Live Streaming Playlist", "playlist.icns", "m3u8"]]
	}

	// MARK: - Properties / metadata (delegated)

	@objc func properties() -> [AnyHashable: Any]? {
		var properties = (decoder?.properties() as? [AnyHashable: Any]) ?? [:]

		if !isLiveStream && totalFrames > 0 {
			properties["totalFrames"] = totalFrames
		} else {
			// Live: totalFrames is unknown. Cog uses -1 to indicate that.
			properties["totalFrames"] = -1
		}

		// Live streams can't be seeked; tell Cog so the UI disables seek.
		if isLiveStream {
			properties["seekable"] = false
		}

		return properties
	}

	@objc func metadata() -> [AnyHashable: Any]? {
		return decoder?.metadata() ?? [:]
	}

	// MARK: - Open / Close

	func open(_ s: CogSource) -> Bool {
		source = s
		sourceURL = s.url()

		guard let scheme = sourceURL?.scheme, scheme == "http" || scheme == "https" else {
			NSLog("HLS: refusing to open non-http(s) URL: %@", sourceURL?.absoluteString ?? "")
			return false
		}

		do {
			playlist = try HLSPlaylistParser.parsePlaylist(from: s)
		} catch {
			NSLog("HLS: failed to parse playlist: %@", error.localizedDescription)
			return false
		}

		guard var playlist else { return false }

		// If this is a master playlist, pick the highest-bandwidth variant
		// and re-fetch its media playlist.
		if playlist.isMasterPlaylist {
			var best: HLSVariant?
			for v in playlist.variants {
				if best == nil || v.bandwidth > best!.bandwidth { best = v }
			}
			guard let best, let bestURL = best.url else {
				NSLog("HLS: master playlist has no usable variants")
				return false
			}

			guard let variantSource = AudioSource.audioSource(for: bestURL), variantSource.open(bestURL) else {
				NSLog("HLS: failed to open variant playlist")
				return false
			}

			let media = try? HLSPlaylistParser.parsePlaylist(from: variantSource)
			variantSource.close()

			guard let media, !media.isMasterPlaylist else {
				NSLog("HLS: variant did not yield a media playlist")
				return false
			}
			playlist = media
			self.playlist = media
		}

		isLiveStream = playlist.isLiveStream

		if playlist.segments.isEmpty {
			NSLog("HLS: media playlist has no segments")
			return false
		}

		// Reject encryption -- not implemented in this version.
		if playlist.segments[0].encrypted {
			NSLog("HLS: encrypted segments are not supported in this build")
			return false
		}

		// Build a clean URL for the in-memory source. Strip any fragment so
		// FFMPEGDecoder doesn't interpret it as a subsong index.
		var comps = URLComponents(url: sourceURL!, resolvingAgainstBaseURL: false)
		comps?.fragment = nil
		let cleanURL = comps?.url ?? sourceURL!

		let mem = HLSMemorySource(url: cleanURL, mimeType: "application/octet-stream")
		memorySource = mem

		// Synchronously fetch the first segment so FFmpeg has data to probe
		// against, and so we can detect the segment mime type before we
		// commit to opening a decoder.
		let manager = HLSSegmentManager(playlist: playlist)
		manager.memorySource = mem
		segmentManager = manager

		let firstData: Data
		do {
			firstData = try manager.downloadSegment(atIndex: 0)
		} catch {
			NSLog("HLS: failed to fetch first segment: %@", error.localizedDescription)
			return false
		}

		let segMime = manager.lastObservedMimeType ?? "audio/mpeg"
		mem.setMimeType(segMime)

		// Give the underlying decoder a fake filename so anything in Cog
		// that sniffs by extension behaves sanely.
		if let fakeName = fakeFilename(forMimeType: segMime) {
			let fakeURL = cleanURL.deletingLastPathComponent().appendingPathComponent(fakeName)
			mem.setUrl(fakeURL)
		}

		mem.appendData(firstData)

		// Start the background fetcher from segment index 1.
		manager.startFetching(fromIndex: 1)

		// Open FFmpeg directly. HLS segments are most commonly MPEG-TS,
		// which the extension lookup doesn't route to anything (no plugin
		// claims .ts), so going straight to FFmpeg gives the most coverage.
		guard let dec = makeFFMPEGDecoder() else {
			NSLog("HLS: FFMPEGDecoder class not available")
			return false
		}
		decoder = dec

		if !dec.open(mem) {
			NSLog("HLS: FFmpeg failed to open memory source")
			return false
		}

		// Compute totalDuration / totalFrames for VOD only.
		totalDuration = isLiveStream ? 0.0 : manager.totalDuration()
		if !isLiveStream && totalDuration > 0 {
			let props = dec.properties()
			let sr = (props?["sampleRate"] as? NSNumber)?.doubleValue ?? 0
			if sr > 0 {
				totalFrames = Int(totalDuration * sr)
			} else {
				totalFrames = 0
			}
		} else {
			totalFrames = 0
		}

		registerObservers()
		return true
	}

	func close() {
		stateLock.lock()

		segmentManager?.stop()

		removeObservers()

		if let decoder {
			decoder.close()
			self.decoder = nil
		}

		if let memorySource {
			memorySource.close()
			self.memorySource = nil
		}

		segmentManager = nil
		playlist = nil
		source = nil

		stateLock.unlock()
	}

	func interrupt() {
		segmentManager?.interrupt()
		memorySource?.interrupt()
		if let obj = decoder as? NSObject, obj.responds(to: Selector(("interrupt"))) {
			obj.perform(Selector(("interrupt")))
		}
	}

	// MARK: - Read / Seek

	func readAudio() -> AudioChunk? {
		var chunk = decoder?.readAudio()

		// If a seek left us with frames to discard inside the new starting
		// segment, drop chunks until we've consumed enough.
		while let c = chunk, pendingSkipFrames > 0 {
			let frames = c.frameCount()
			if frames <= pendingSkipFrames {
				pendingSkipFrames -= frames
				chunk = decoder?.readAudio()
			} else {
				// Trim the leading pendingSkipFrames frames off this chunk.
				_ = c.removeSamples(pendingSkipFrames)
				pendingSkipFrames = 0
				break
			}
		}

		return chunk
	}

	func seek(_ frame: Int) -> Int {
		if isLiveStream {
			return -1
		}
		var frame = frame
		if frame < 0 { frame = 0 }

		let props = decoder?.properties()
		let sr = (props?["sampleRate"] as? NSNumber)?.doubleValue ?? 0
		if sr <= 0 {
			NSLog("HLS: seek failed -- decoder hasn't reported a sample rate")
			return -1
		}

		let targetTime = Double(frame) / sr

		// Find the segment that contains this time, and the start time of
		// that segment.
		var accum = 0.0
		var targetIndex = 0
		var segmentStartTime = 0.0
		let segs = playlist?.segments ?? []
		for i in 0..<segs.count {
			let seg = segs[i]
			if targetTime < accum + seg.duration {
				targetIndex = i
				segmentStartTime = accum
				break
			}
			accum += seg.duration
			// If we run off the end, clamp to the last segment.
			targetIndex = i
			segmentStartTime = accum - seg.duration
		}

		let segmentStartFrame = Int(segmentStartTime * sr)
		var offsetFrames = frame - segmentStartFrame
		if offsetFrames < 0 { offsetFrames = 0 }

		// Try to fetch the new starting segment BEFORE tearing anything
		// down. If the network fetch fails we'd rather leave the existing
		// decoder running than drop the user into a broken state.
		let segData: Data
		do {
			segData = try segmentManager!.downloadSegment(atIndex: targetIndex)
		} catch {
			NSLog("HLS: seek fetch failed for segment %d: %@", targetIndex, error.localizedDescription)
			return -1
		}

		stateLock.lock()

		// Pause the fetcher and clear the in-flight memory buffer.
		segmentManager?.stop()
		memorySource?.reset()

		// Tear down the old FFmpeg decoder (also drops KVO observers).
		removeObservers()
		decoder?.close()
		decoder = nil

		// Feed the new starting segment and resume fetching one segment later.
		memorySource?.appendData(segData)
		segmentManager?.startFetching(fromIndex: targetIndex + 1)

		// Reopen FFmpeg against the freshly-primed memory source.
		guard let dec = makeFFMPEGDecoder() else {
			stateLock.unlock()
			return -1
		}
		decoder = dec
		if !dec.open(memorySource!) {
			NSLog("HLS: FFmpeg reopen after seek failed")
			stateLock.unlock()
			return -1
		}

		registerObservers()

		// Discard the leading offsetFrames within the new segment so we
		// land on the requested frame.
		pendingSkipFrames = offsetFrames

		stateLock.unlock()

		return frame
	}

	// MARK: - Helpers

	private func makeFFMPEGDecoder() -> CogDecoder? {
		guard let ffmpegClass = NSClassFromString("FFMPEGDecoder") as? NSObject.Type else {
			return nil
		}
		return ffmpegClass.init() as? CogDecoder
	}

	private func fakeFilename(forMimeType mime: String) -> String? {
		let m = mime.lowercased()
		if m.hasPrefix("audio/aac") || m.hasPrefix("audio/aacp") { return "stream.aac" }
		if m.hasPrefix("audio/mpeg") || m.hasPrefix("audio/mp3") { return "stream.mp3" }
		if m.hasPrefix("audio/mp4") || m.hasPrefix("audio/m4a") { return "stream.m4a" }
		if m.hasPrefix("video/mp2t") || m.hasPrefix("audio/mp2t") { return "stream.ts" }
		if m.hasPrefix("video/mp4") { return "stream.mp4" }
		return nil
	}

	private func registerObservers() {
		if observersAdded { return }
		guard let obj = decoder as? NSObject else { return }
		obj.addObserver(self, forKeyPath: "properties", options: [], context: &kHLSDecoderContext)
		obj.addObserver(self, forKeyPath: "metadata", options: [], context: &kHLSDecoderContext)
		observersAdded = true
	}

	private func removeObservers() {
		if observersAdded, let obj = decoder as? NSObject {
			obj.removeObserver(self, forKeyPath: "properties", context: &kHLSDecoderContext)
			obj.removeObserver(self, forKeyPath: "metadata", context: &kHLSDecoderContext)
			observersAdded = false
		}
	}

	override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
		if context == &kHLSDecoderContext {
			if let keyPath {
				willChangeValue(forKey: keyPath)
				didChangeValue(forKey: keyPath)
			}
		} else {
			super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
		}
	}
}
