//
//  ArchiveContainer.swift
//  ArchiveSource
//
//  Created by Christoper Snowhill on 10/8/07.
//  Copyright 2013 __NoWork, Inc__. All rights reserved.
//

import CogAudio
import Foundation

private let fexInitialized: Void = {
	fex_init()
}()

private func pathPackString(_ src: String) -> String {
	return "|\(src.utf16.count)|\(src)|"
}

private let escapeAllowed: CharacterSet = {
	return CharacterSet(charactersIn: "%#?").inverted
}()

private func escapeURLDelimiters(_ src: String) -> String {
	return src.addingPercentEncoding(withAllowedCharacters: escapeAllowed) ?? src
}

private func makeUnpackPath(_ archive: String, file: String, name: String) -> String {
	return "unpack://\(name)\(escapeURLDelimiters(pathPackString(archive)))\(escapeURLDelimiters(file))"
}

@objc(ArchiveContainer)
class ArchiveContainer: NSObject, CogContainer {
	@objc class func fileTypes() -> [Any] {
		return ["zip", "rar", "7z", "rsn", "vgm7z", "gz"]
	}

	@objc class func mimeTypes() -> [Any] {
		return ["application/zip", "application/x-gzip", "application/x-rar-compressed", "application/x-7z-compressed"]
	}

	@objc class func priority() -> Float {
		return 1.0
	}

	@objc class func url(forFile file: String, inArchive archive: String) -> URL {
		let path = makeUnpackPath(archive, file: file, name: "fex")
		return URL(dataRepresentation: Data(path.utf8), relativeTo: nil)!
	}

	@objc class func urls(forContainerURL url: URL) -> [Any] {
		_ = fexInitialized

		if !url.isFileURL {
			return []
		}

		/* The archive path gets baked into every unpack:// URL below, so it has
		 * to be a real path rather than a file reference. */
		let normalizedURL = CogNormalizeURL(url) ?? url

		let broker = (NSClassFromString("SandboxBroker") as? CogSandboxBroker.Type)?.shared()
		let sbHandle = broker?.beginFolderAccess(normalizedURL)

		var fex: OpaquePointer?
		let error = fex_open(&fex, normalizedURL.path)
		if error != nil {
			broker?.endFolderAccess(sbHandle)
			return []
		}

		var files: [URL] = []

		// Folders skip playlists by default too
		let playlistTypes: Set<String> = ["m3u", "m3u8", "pls"]
		let audioTypes = (NSClassFromString("AudioPlayer") as? NSObject.Type)?.perform(NSSelectorFromString("fileTypes"))?.takeUnretainedValue() as? [String] ?? []

		while fex_done(fex) == 0 {
			let name = (guess_encoding_of_string(fex_name(fex)) as String?) ?? ""
			let type = (name as NSString).pathExtension.lowercased()
			if !playlistTypes.contains(type) && audioTypes.contains(type) {
				files.append(ArchiveContainer.url(forFile: name, inArchive: normalizedURL.path))
			}
			fex_next(fex)
		}

		fex_close(fex)

		broker?.endFolderAccess(sbHandle)

		// What a container lists is not opened again, so an archive holding one
		// file with several tracks lists its tracks here.
		if files.count == 1 {
			let tracks = (NSClassFromString("AudioContainer") as? NSObject.Type)?.perform(NSSelectorFromString("urlsForContainerURL:"), with: files[0])?.takeUnretainedValue() as? [Any] ?? []
			if tracks.count > 1 {
				return tracks
			}
		}

		return files
	}
}
