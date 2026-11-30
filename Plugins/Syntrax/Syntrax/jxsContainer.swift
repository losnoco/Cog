//
//  jxsContainer.swift
//  Syntrax-c
//
//  Created by Christopher Snowhill on 03/14/16.
//  Copyright 2016 __NoWork, Inc__. All rights reserved.
//

import CogAudio
import Foundation

@objc(jxsContainer)
class jxsContainer: NSObject, CogContainer {
	@objc class func fileTypes() -> [Any] {
		return jxsDecoder.fileTypes()
	}

	@objc class func mimeTypes() -> [Any] {
		return jxsDecoder.mimeTypes()
	}

	@objc class func priority() -> Float {
		return jxsDecoder.priority()
	}

	@objc class func urls(forContainerURL url: URL) -> [Any] {
		return urls(forContainerURL: url, trackInfo: nil)
	}

	@objc class func urls(forContainerURL url: URL, trackInfo: AutoreleasingUnsafeMutablePointer<NSDictionary?>?) -> [Any] {
		if url.fragment != nil {
			// input url already has fragment defined - no need to expand further
			return [url]
		}

		guard let source = AudioSource.audioSource(for: url), source.open(url), source.seekable() else {
			return []
		}

		if !source.seek(0, whence: SEEK_END) { return [] }
		let size = source.tell()
		if size <= 0 { return [] }
		if !source.seek(0, whence: SEEK_SET) { return [] }

		let data = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
		if source.read(data, amount: size) != size {
			data.deallocate()
			return []
		}

		var synSong: UnsafeMutablePointer<JT1Song>?
		if jxsfile_readSongMem(data, size, &synSong) != 0 {
			data.deallocate()
			return []
		}
		data.deallocate()

		guard let synSong else { return [] }

		let subsongs = Int(synSong.pointee.nrofsongs)

		var tracks: [URL] = []

		if subsongs != 0 {
			for i in 0..<subsongs {
				if let trackURL = URL(string: url.absoluteString + "#\(i)") {
					tracks.append(trackURL)
				}
			}
		}

		if let trackInfo {
			trackInfo.pointee = trackInfoForSong(synSong, tracks: tracks)
		}

		jxsfile_freeSong(synSong)

		return tracks
	}

	// Every track's length and title from the song just read.
	private class func trackInfoForSong(_ synSong: UnsafeMutablePointer<JT1Song>, tracks: [URL]) -> NSDictionary {
		let sampleRate = jxsDecoder.sampleRate()
		let info = NSMutableDictionary(capacity: tracks.count)

		// Measuring a track rewrites its subsong's tempo and groove; put them
		// back after each track, as the decoder measures a song fresh.
		let subsongs = Int(synSong.pointee.nrofsongs)
		let songspd = UnsafeMutablePointer<Int32>.allocate(capacity: subsongs * 2)
		defer { songspd.deallocate() }
		let groove = songspd + subsongs
		for i in 0..<subsongs {
			songspd[i] = synSong.pointee.subsongs![i]!.pointee.songspd
			groove[i] = synSong.pointee.subsongs![i]!.pointee.groove
		}

		var i = 0
		for track in tracks {
			// A player of its own, as the decoder has
			guard let synPlayer = jaytrax_init() else { break }

			if jaytrax_loadSong(synPlayer, synSong) != 0 {
				var framesLength = 0, totalFrames = 0
				jxsDecoder.getFramesLength(&framesLength, totalFrames: &totalFrames, forPlayer: synPlayer, track: Int32(i), sampleRate: sampleRate)

				let properties = jxsDecoder.properties(withSampleRate: sampleRate, totalFrames: totalFrames)
				let metadata = jxsMetadataReader.metadata(forSubsong: synSong.pointee.subsongs![i]!)
				let entryInfo = NSMutableDictionary(dictionary: properties)
				entryInfo.addEntries(from: metadata)
				info[track] = entryInfo
			}

			jaytrax_free(synPlayer)

			for j in 0..<subsongs {
				synSong.pointee.subsongs![j]!.pointee.songspd = songspd[j]
				synSong.pointee.subsongs![j]!.pointee.groove = groove[j]
			}

			i += 1
		}

		return info
	}
}
