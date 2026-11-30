//
//  ArchiveSource.swift
//  ArchiveSource
//
//  Created by Christopher Snowhill on 10/4/13.
//  Copyright 2013 __NoWork, Inc__. All rights reserved.
//

import CogAudio
import Foundation

private func pathUnpackString(_ src: NSString, remainder: inout NSRange) -> String? {
	var bar = src.range(of: "|")
	if bar.location != 0 || bar.length != 1 {
		return nil
	}
	let next = NSRange(location: 1, length: src.length - 1)
	bar = src.range(of: "|", options: [], range: next)
	if bar.length != 1 {
		return nil
	}
	let lengthRange = NSRange(location: 1, length: bar.location - 1)
	let length = (src.substring(with: lengthRange) as NSString).integerValue
	if length >= (src.length - bar.location - 1) {
		return nil
	}
	let pathRange = NSRange(location: bar.location + 1, length: length)
	let ret = src.substring(with: pathRange)
	remainder.location = bar.location + length + 1
	remainder.length = src.length - remainder.location
	return ret
}

private func parseUnpackPath(_ src: NSString, archive: inout String?, file: inout String?, type: inout String?) -> Bool {
	var range = src.range(of: "|")
	if range.length != 1 {
		return false
	}
	range.length = src.length - range.location
	let typeRange = NSRange(location: 9, length: range.location - 9)
	type = src.substring(with: typeRange)
	let url = src.substring(with: range)
	archive = pathUnpackString(url as NSString, remainder: &range)
	if archive == nil {
		return false
	}
	range.location += 1
	range.length -= 1
	file = (url as NSString).substring(with: range)
	return true
}

// The archive and the file in it that `url` names, its fragment left off.
private func parseUnpackURL(_ url: URL, archive: inout String?, file: inout String?) -> Bool {
	var urlString = url.absoluteString
	if url.fragment != nil {
		let r = (urlString as NSString).range(of: "#", options: .backwards)
		urlString = (urlString as NSString).substring(to: r.location)
	}

	var type: String?
	if !parseUnpackPath((urlString.removingPercentEncoding ?? "") as NSString, archive: &archive, file: &file, type: &type) {
		return false
	}

	if type != "fex" {
		return false
	}

	/* An unpack:// URL stored before archive paths were normalized can still
	 * carry a file reference, which fex_open() cannot use. */
	archive = CogNormalizeFilePath(archive)
	return true
}

@objc(ArchiveSource)
class ArchiveSource: NSObject, CogSource {
	private var fex: OpaquePointer?
	private var data: UnsafeRawPointer?
	private var offset = 0
	private var size = 0
	private var _url: URL?
	private var sbHandle: UnsafeRawPointer?

	deinit {
		close()
	}

	func open(_ url: URL) -> Bool {
		_url = url

		var archive: String?
		var file: String?

		if !parseUnpackURL(url, archive: &archive, file: &file) {
			return false
		}

		let broker = (NSClassFromString("SandboxBroker") as? CogSandboxBroker.Type)?.shared()
		sbHandle = broker?.beginFolderAccess(URL(fileURLWithPath: archive!))

		let error = fex_open(&fex, archive!)
		if error != nil {
			return false
		}

		while fex_done(fex) == 0 {
			if file == (guess_encoding_of_string(fex_name(fex)) as String?) {
				break
			}
			fex_next(fex)
		}

		if fex_done(fex) != 0 {
			return false
		}

		if fex_data(fex, &data) != nil {
			return false
		}

		offset = 0
		size = Int(fex_size(fex))

		return true
	}

	func seekable() -> Bool {
		return true
	}

	func seek(_ position: Int, whence: Int32) -> Bool {
		var position = position
		switch whence {
		case SEEK_CUR:
			position += offset
		case SEEK_END:
			position += size
		default:
			break
		}

		offset = position

		return offset <= size
	}

	func tell() -> Int {
		return offset
	}

	func read(_ buffer: UnsafeMutableRawPointer?, amount: Int) -> Int {
		if offset >= size {
			return 0
		}
		var amount = amount
		if size - offset < amount {
			amount = size - offset
		}
		memcpy(buffer, data! + offset, amount)
		offset += amount
		return amount
	}

	func close() {
		if let fex {
			fex_close(fex)
			self.fex = nil
		}

		if let sbHandle {
			let broker = (NSClassFromString("SandboxBroker") as? CogSandboxBroker.Type)?.shared()
			broker?.endFolderAccess(sbHandle)
			self.sbHandle = nil
		}
	}

	@objc(filesBesideURL:)
	func filesBesideURL(_ url: URL) -> [AnyHashable: Any] {
		var archive: String?
		var file: String?

		if !parseUnpackURL(url, archive: &archive, file: &file) {
			return [:]
		}

		let folder = (file! as NSString).deletingLastPathComponent

		let broker = (NSClassFromString("SandboxBroker") as? CogSandboxBroker.Type)?.shared()
		let handle = broker?.beginFolderAccess(URL(fileURLWithPath: archive!))

		var files: [String: URL] = [:]

		// Its own handle, since moving this source's would free the data it reads.
		var listing: OpaquePointer?
		if fex_open(&listing, archive!) == nil {
			while fex_done(listing) == 0 {
				let name = (guess_encoding_of_string(fex_name(listing)) as String?) ?? ""
				if (name as NSString).deletingLastPathComponent == folder {
					files[(name as NSString).lastPathComponent] = ArchiveContainer.url(forFile: name, inArchive: archive!)
				}
				fex_next(listing)
			}
			fex_close(listing)
		}

		broker?.endFolderAccess(handle)

		return files
	}

	func url() -> URL! {
		return _url
	}

	func mimeType() -> String! {
		return nil
	}

	@objc class func schemes() -> [Any] {
		return ["unpack"]
	}
}
