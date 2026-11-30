//
//  VGMInterface.swift
//  VGMStream
//
//  Created by Christopher Snowhill on 9/1/17.
//  Copyright 2017 __LoSnoCo__. All rights reserved.
//

import CogAudio
import Foundation

private func logCallback(_ level: Int32, _ str: UnsafePointer<CChar>?) {
	NSLog("%s", str ?? "")
}

func register_log_callback() {
	libvgmstream_set_log(LIBVGMSTREAM_LOG_LEVEL_ALL, logCallback)
}

// Holds the CogSource a libstreamfile reads from, kept alive for the
// streamfile's lifetime via Unmanaged.passRetained (the CFBridgingRetain the
// Objective-C version used).
private final class VFSContext {
	let source: CogSource
	var offset: Int64 = 0
	var fileSize: Int64 = 0
	let nameBuf: UnsafeMutablePointer<CChar>

	init(source: CogSource, path: String) {
		self.source = source
		self.nameBuf = strdup(path)!
	}

	deinit {
		free(nameBuf)
	}
}

private func vfsRead(_ userData: UnsafeMutableRawPointer?, _ dst: UnsafeMutablePointer<UInt8>?, _ offset: Int64, _ length: Int32) -> Int32 {
	let ctx = Unmanaged<VFSContext>.fromOpaque(userData!).takeUnretainedValue()

	if dst == nil || length <= 0 || offset < 0 {
		return 0
	}

	if ctx.offset != offset {
		let ok = offset <= ctx.fileSize && ctx.source.seek(Int(offset), whence: SEEK_SET)
		if !ok {
			return 0
		}
		ctx.offset = offset
	}

	let bytesRead = ctx.source.read(dst, amount: Int(length))
	ctx.offset += Int64(bytesRead)

	return Int32(bytesRead)
}

private func vfsGetSize(_ userData: UnsafeMutableRawPointer?) -> Int64 {
	let ctx = Unmanaged<VFSContext>.fromOpaque(userData!).takeUnretainedValue()
	return ctx.fileSize
}

private func vfsGetName(_ userData: UnsafeMutableRawPointer?) -> UnsafePointer<CChar>? {
	let ctx = Unmanaged<VFSContext>.fromOpaque(userData!).takeUnretainedValue()
	return UnsafePointer(ctx.nameBuf)
}

private func vfsOpen(_ userData: UnsafeMutableRawPointer?, _ filename: UnsafePointer<CChar>?) -> UnsafeMutablePointer<libstreamfile_t>? {
	guard let filename else {
		return nil
	}
	return open_vfs(filename)
}

private func vfsClose(_ libsf: UnsafeMutablePointer<libstreamfile_t>?) {
	guard let libsf else { return }
	if let userData = libsf.pointee.user_data {
		Unmanaged<VFSContext>.fromOpaque(userData).release()
	}
	libsf.deallocate()
}

private func openVFSByCogSource(_ file: CogSource, path: UnsafePointer<CChar>) -> UnsafeMutablePointer<libstreamfile_t>? {
	let libsf = UnsafeMutablePointer<libstreamfile_t>.allocate(capacity: 1)
	libsf.pointee.read = vfsRead
	libsf.pointee.get_size = vfsGetSize
	libsf.pointee.get_name = vfsGetName
	libsf.pointee.open = vfsOpen
	libsf.pointee.close = vfsClose

	let ctx = VFSContext(source: file, path: String(cString: path))
	libsf.pointee.user_data = Unmanaged.passRetained(ctx).toOpaque()

	if !file.seekable() {
		vfsClose(libsf)
		return nil
	}

	file.seek(0, whence: SEEK_END)
	ctx.fileSize = Int64(file.tell())
	file.seek(0, whence: SEEK_SET)

	return libsf
}

func open_vfs(_ path: UnsafePointer<CChar>) -> UnsafeMutablePointer<libstreamfile_t>? {
	var urlString = String(cString: path)
	var url = URL(dataRepresentation: Data(urlString.utf8), relativeTo: nil)

	if let fragment = url?.fragment {
		// .TXTP fragments need an override here
		let len = fragment.utf16.count
		if len > 5 && String(fragment.suffix(5)) == ".txtp" {
			urlString = urlString.replacingOccurrences(of: "#", with: "%23")
			url = URL(dataRepresentation: Data(urlString.utf8), relativeTo: nil)
		}
	}

	guard let url, let infile = AudioSource.audioSource(for: url), infile.open(url) else {
		return nil
	}

	return openVFSByCogSource(infile, path: path)
}
