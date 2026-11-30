//
//  HLSMemorySource.swift
//  HLS
//
//  Created by Claude on 2026-05-05.
//  Rewritten by Christopher Snowhill on 2026-05-06
//  Copyright 2026 __LoSnoCo__. All rights reserved.
//
//  An in-memory CogSource implementation backed by a queue of Data
//  chunks. The producer (HLSSegmentManager's fetcher thread) appends
//  segment payloads with appendData(_:); the consumer (the underlying
//  audio decoder) calls read(_:amount:) and the call blocks until enough
//  data is available or the stream is marked as ended / closed.
//
//  The source is non-seekable. Callers that need to "seek" should call
//  reset() and then re-feed segment data starting from the new playback
//  position; HLSDecoder does this when handling seek(_:).
//

import CogAudio
import Foundation

@objc(HLSMemorySource)
class HLSMemorySource: NSObject, CogSource {
	private var chunks: [Data] = []   // queued segment data
	private var frontOffset = 0       // bytes already consumed within chunks[0]
	private var position: Int64 = 0   // total bytes returned by read since start/last reset
	private var eof = false           // producer has signaled end of stream
	private var closed = false        // consumer has called close
	private let cond = NSCondition()  // guards chunks / frontOffset / flags

	private var _url: URL?
	private var _mimeType: String?

	init(url: URL, mimeType: String) {
		_url = url
		_mimeType = mimeType
		super.init()
	}

	deinit {
		close()
	}

	// MARK: - Producer API

	func appendData(_ data: Data) {
		if data.isEmpty { return }
		cond.lock()
		if !closed {
			chunks.append(data)
			cond.broadcast()
		}
		cond.unlock()
	}

	func markEndOfStream() {
		cond.lock()
		eof = true
		cond.broadcast()
		cond.unlock()
	}

	func reset() {
		cond.lock()
		chunks.removeAll()
		frontOffset = 0
		position = 0
		eof = false
		cond.broadcast()
		cond.unlock()
	}

	func bufferedSegmentCount() -> Int {
		cond.lock()
		let n = chunks.count
		cond.unlock()
		return n
	}

	func setUrl(_ url: URL) {
		cond.lock()
		_url = url
		cond.unlock()
	}

	func setMimeType(_ mimeType: String) {
		cond.lock()
		_mimeType = mimeType
		cond.unlock()
	}

	// MARK: - CogSource

	@objc class func schemes() -> [Any] {
		return [] // private; HLSDecoder hands instances to underlying decoders directly
	}

	func url() -> URL! {
		cond.lock()
		let u = _url
		cond.unlock()
		return u
	}

	func mimeType() -> String! {
		cond.lock()
		let m = _mimeType
		cond.unlock()
		return m
	}

	func open(_ url: URL) -> Bool {
		cond.lock()
		_url = url
		cond.unlock()
		return true
	}

	func seekable() -> Bool {
		return false
	}

	func seek(_ position: Int, whence: Int32) -> Bool {
		// We don't support seeking. HLSDecoder reuses this source by calling
		// reset() and re-feeding it from a new segment, never by seeking it.
		return false
	}

	func tell() -> Int {
		cond.lock()
		let p = Int(position)
		cond.unlock()
		return p
	}

	func read(_ buffer: UnsafeMutableRawPointer?, amount: Int) -> Int {
		if amount <= 0 { return 0 }
		guard let dst = buffer else { return 0 }

		var totalRead = 0

		cond.lock()
		while totalRead < amount {
			if closed { break }

			// Wait for data if the queue is empty and the producer hasn't
			// signaled EOF. The consumer may sit here for a long time
			// (network RTT + segment download), but it gets unblocked
			// promptly by appendData / markEndOfStream / close.
			while chunks.isEmpty && !eof && !closed {
				cond.wait()
			}

			if chunks.isEmpty {
				// Either EOF or closed -- return what we have, even if 0.
				break
			}

			let front = chunks[0]
			let available = front.count - frontOffset
			let toCopy = min(available, amount - totalRead)

			if toCopy > 0 {
				front.withUnsafeBytes { raw in
					dst.advanced(by: totalRead).copyMemory(from: raw.baseAddress!.advanced(by: frontOffset), byteCount: toCopy)
				}
				frontOffset += toCopy
				position += Int64(toCopy)
				totalRead += toCopy
			}

			if frontOffset >= front.count {
				chunks.removeFirst()
				frontOffset = 0
				// Wake any backpressure-waiters in the producer.
				cond.broadcast()
			}
		}
		cond.unlock()

		return totalRead
	}

	func close() {
		cond.lock()
		closed = true
		eof = true
		chunks.removeAll()
		frontOffset = 0
		cond.broadcast()
		cond.unlock()
	}

	func interrupt() {
		close()
	}
}
