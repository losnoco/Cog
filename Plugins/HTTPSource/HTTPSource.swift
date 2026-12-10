//
//  HTTPSource.swift
//  HTTPSource
//
//  Created by Vincent Spader on 3/1/07.
//  Replaced by Christopher Snowhill on 3/7/20.
//  Copyright 2020-2026 __LoSnoCo__. All rights reserved.
//

import CogAudio
import Foundation
import os
import Security

private let httpLog = Logger(subsystem: "org.cogx.cog", category: "HTTPSource")

private let MAX_METADATA = 4096
private let TIMEOUT: TimeInterval = 10 // in seconds

// Reconnects: the first is immediate, later ones wait twice as long each time,
// up to the maximum. A connection that delivers RETRY_RESET_BYTES counts as a
// success and starts the count again.
private let RETRY_MAX_ATTEMPTS = 8
private let RETRY_DELAY_INITIAL: TimeInterval = 0.5
private let RETRY_DELAY_MAX: TimeInterval = 8
private let RETRY_RESET_BYTES = 64 * 1024

private let HTTP_STREAMING_BUFFER_SIZE_DEFAULT = 0x40000
private let HTTP_STREAMING_BUFFER_SIZE_MIN = 0x10000
private let HTTP_STREAMING_BUFFER_SIZE_MAX = 0x8000000

private let RETRY_OVERLAP_SIZE_MAX = HTTP_STREAMING_BUFFER_SIZE_DEFAULT
private let RETRY_OVERLAP_MIN_MATCH = 512
private let RETRY_OVERLAP_BUFFER_RESERVE = 5000

private enum Status: UInt8 {
	case unstarted = 0
	case initial = 1
	case reading = 2
	case finished = 3
	case aborted = 4
	case seek = 5
	case retry = 6
}

private func httpStreamingBufferSizeFromDefaults() -> Int {
	let requested = UserDefaults.standard.integer(forKey: "httpStreamingBufferSize")
	if requested < HTTP_STREAMING_BUFFER_SIZE_MIN ||
		requested > HTTP_STREAMING_BUFFER_SIZE_MAX ||
		(requested & (requested - 1)) != 0 {
		return HTTP_STREAMING_BUFFER_SIZE_DEFAULT
	}
	return requested
}

@objc(HTTPSource)
class HTTPSource: NSObject, CogHTTPSource, URLSessionDelegate, URLSessionDataDelegate, URLSessionTaskDelegate {
	private var sourceURL: URL?

	private var redirectsRemaining = 0

	private var pos: Int64 = 0
	private var length: Int64 = 0
	private var remaining = 0 // remaining bytes in buffer read from stream
	private var skipbytes: Int64 = 0
	private var bufferSize = 0
	private var bufferMask: Int64 = 0
	private var buffer: UnsafeMutablePointer<UInt8>?
	private var retryOverlapBuffer: UnsafeMutablePointer<UInt8>?
	private var retryOverlapSize = 0
	private var retryOverlapOffset = 0
	private var retryOverlapCandidateBytes = 0 // reconnect bytes appended but not yet exposed to the decoder
	private var retryOverlapTail: Int64 = 0 // absolute end of audio trusted before the reconnect

	private let mutex = NSLock()

	private var nheaderpackets: UInt8 = 0
	private var contentType: String?
	private var session: URLSession?
	private var dataTask: URLSessionDataTask?
	private var lastReadTime: Date?
	private var status: Status = .unstarted
	private var icyMetaint = 0
	private var waitMeta = 0

	private let metadataBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: MAX_METADATA)
	private var metadataSize = 0 // size of metadata in stream
	private var metadataHaveSize = 0 // amount which is already in metadata buffer

	private var needAbort = false
	private var interruptRequested = false

	private var album: String?
	private var artist: String?
	private var title: String?
	private var genre: String?

	// flags
	private var seektoend = false // indicates that next tell must return length
	private var gotheader = false // all headers (including ICY) processed (start reading body)
	private var icyheader = false // currently reading ICY headers
	private var gotsomeheader = false // got some headers before body started
	private var gotmetadata = false // got some metadata
	private var continuousStream = false // stream-style source; reconnect clean socket closes instead of EOF
	private var retryOverlapMatched = false // retry stream aligned against the snapshot
	private var retryAttempts = 0 // reconnects since the last connection that delivered data
	private var retryNotBefore: Date? // when the scheduled reconnect may start
	private var bytesSinceConnect = 0

	override init() {
		super.init()
		metadataBuffer.initialize(repeating: 0, count: MAX_METADATA)
	}

	deinit {
		close()
		freeBuffers()
		metadataBuffer.deallocate()
	}

	// MARK: - Buffers

	private func freeBuffers() {
		buffer?.deallocate()
		retryOverlapBuffer?.deallocate()
		buffer = nil
		retryOverlapBuffer = nil
		bufferSize = 0
		bufferMask = 0
	}

	private func allocateBuffers() -> Bool {
		freeBuffers()

		bufferSize = httpStreamingBufferSizeFromDefaults()
		bufferMask = Int64(bufferSize - 1)
		buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
		buffer!.initialize(repeating: 0, count: bufferSize)
		let overlapCapacity = min(bufferSize, RETRY_OVERLAP_SIZE_MAX)
		retryOverlapBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: overlapCapacity)
		retryOverlapBuffer!.initialize(repeating: 0, count: overlapCapacity)
		return true
	}

	// MARK: - Retry overlap

	private func retryOverlapClear() {
		retryOverlapSize = 0
		retryOverlapOffset = 0
		retryOverlapCandidateBytes = 0
		retryOverlapTail = 0
		retryOverlapMatched = false
	}

	private func retryOverlapRollbackCandidatesLocked() {
		if retryOverlapCandidateBytes <= 0 {
			return
		}

		let candidateBytes = retryOverlapCandidateBytes
		let expectedTail = retryOverlapTail + Int64(candidateBytes)
		let actualTail = pos + Int64(remaining)
		if candidateBytes > remaining || actualTail != expectedTail {
			retryOverlapClear()
			return
		}

		remaining -= candidateBytes
		retryOverlapCandidateBytes = 0
	}

	private func retryOverlapSnapshotLocked() {
		let tail = pos + Int64(remaining)
		if retryOverlapSize > 0 || tail <= 0 {
			return
		}

		retryOverlapSize = Int(min(Int64(min(bufferSize, RETRY_OVERLAP_SIZE_MAX)), tail))
		retryOverlapOffset = 0
		retryOverlapCandidateBytes = 0
		retryOverlapTail = tail
		retryOverlapMatched = false

		let overlapSize = retryOverlapSize
		let readpos = Int((tail - Int64(retryOverlapSize)) & bufferMask)
		var part1 = bufferSize - readpos
		part1 = min(part1, overlapSize)
		memcpy(retryOverlapBuffer!, buffer! + readpos, part1)

		if part1 < overlapSize {
			memcpy(retryOverlapBuffer! + part1, buffer!, overlapSize - part1)
		}
	}

	private func retryOverlapCandidateLimit() -> Int {
		if retryOverlapSize <= 0 || bufferSize <= RETRY_OVERLAP_BUFFER_RESERVE {
			return 0
		}
		let writable = bufferSize - RETRY_OVERLAP_BUFFER_RESERVE
		return min(retryOverlapSize, writable)
	}

	private func retryOverlapMatchLength(_ a: UnsafePointer<UInt8>, _ asize: Int, _ b: UnsafePointer<UInt8>, _ bsize: Int) -> Int {
		let size = min(asize, bsize)
		var i = 0
		while i < size && a[i] == b[i] {
			i += 1
		}
		return i
	}

	private func retryOverlapFindLocked(_ ptr: UnsafePointer<UInt8>, _ size: Int) -> (inputSkip: Int, overlapOffset: Int)? {
		if retryOverlapSize <= 0 || size == 0 {
			return nil
		}

		var minMatch = min(RETRY_OVERLAP_MIN_MATCH, retryOverlapSize)
		minMatch = min(minMatch, size)
		if minMatch < 32 {
			return nil
		}

		var bestInputSkip = 0
		var bestOverlapOffset = 0
		var bestMatch = 0
		let firstInputByte = ptr[0]

		var offset = 0
		while offset + minMatch <= retryOverlapSize {
			if retryOverlapBuffer![offset] == firstInputByte &&
				memcmp(retryOverlapBuffer! + offset, ptr, minMatch) == 0 {
				let match = retryOverlapMatchLength(retryOverlapBuffer! + offset, retryOverlapSize - offset, ptr, size)
				if match > bestMatch {
					bestInputSkip = 0
					bestOverlapOffset = offset
					bestMatch = match
				}
			}
			offset += 1
		}

		let firstOverlapByte = retryOverlapBuffer![0]
		offset = 1
		while offset + minMatch <= size {
			if ptr[offset] == firstOverlapByte &&
				memcmp(retryOverlapBuffer!, ptr + offset, minMatch) == 0 {
				let match = retryOverlapMatchLength(retryOverlapBuffer!, retryOverlapSize, ptr + offset, size - offset)
				if match > bestMatch {
					bestInputSkip = offset
					bestOverlapOffset = 0
					bestMatch = match
				}
			}
			offset += 1
		}

		if bestMatch < minMatch {
			return nil
		}

		return (bestInputSkip, bestOverlapOffset)
	}

	private func retryOverlapDiscardLocked(_ ptr: UnsafePointer<UInt8>, _ size: Int) -> Int {
		if retryOverlapSize <= 0 || size == 0 {
			return 0
		}

		var ptr = ptr
		var size = size
		var discarded = 0

		if !retryOverlapMatched {
			guard let found = retryOverlapFindLocked(ptr, size) else {
				return 0
			}

			retryOverlapRollbackCandidatesLocked()
			if retryOverlapSize <= 0 {
				return 0
			}

			retryOverlapMatched = true
			retryOverlapOffset = found.overlapOffset
			discarded = found.inputSkip
			ptr += found.inputSkip
			size -= found.inputSkip
		}

		while size > 0 && retryOverlapOffset < retryOverlapSize {
			let cmp = min(size, retryOverlapSize - retryOverlapOffset)
			let match = retryOverlapMatchLength(retryOverlapBuffer! + retryOverlapOffset, cmp, ptr, cmp)
			discarded += match
			ptr += match
			size -= match
			retryOverlapOffset += match

			if match < cmp {
				retryOverlapClear()
				break
			}
		}

		if retryOverlapOffset >= retryOverlapSize {
			retryOverlapClear()
		}

		return discarded
	}

	// MARK: - Data write

	private func dataWriteWrapper(_ ptr: UnsafePointer<UInt8>, _ size: Int) -> Int {
		var ptr = ptr
		var avail = size
		var consumed = 0
		while avail > 0 {
			mutex.lock()
			if status == .seek || status == .retry {
				mutex.unlock()
				return consumed
			}
			if needAbort {
				status = .aborted
				mutex.unlock()
				break
			}

			let discard = retryOverlapDiscardLocked(ptr, avail)
			if discard > 0 {
				ptr += discard
				avail -= discard
				consumed += discard
			}

			if avail == 0 {
				mutex.unlock()
				break
			}

			let trackingCandidate = retryOverlapSize > 0 && !retryOverlapMatched
			// Unverified reconnect data can temporarily use the history half of the ring.
			// The old history needed for matching is preserved in retryOverlapBuffer.
			let maxBuffered = trackingCandidate ? bufferSize : bufferSize / 2
			let sz = maxBuffered - remaining // number of bytes free in buffer

			if sz > RETRY_OVERLAP_BUFFER_RESERVE { // keep a small reserve between producer and consumer
				let cp = min(avail, sz)
				let written = cp
				let writepos = Int((pos + Int64(remaining)) & bufferMask)
				// copy 1st portion (before end of buffer)
				var part1 = bufferSize - writepos
				part1 = min(part1, cp)
				memcpy(buffer! + writepos, ptr, part1)
				ptr += part1
				avail -= part1
				consumed += part1
				remaining += part1
				let cp2 = cp - part1
				if cp2 > 0 {
					memcpy(buffer!, ptr, cp2)
					ptr += cp2
					avail -= cp2
					consumed += cp2
					remaining += cp2
				}

				if trackingCandidate {
					retryOverlapCandidateBytes += written
				}
			}
			mutex.unlock()
			usleep(3000)
		}
		return consumed
	}

	private func parseShoutcastMeta(_ meta: UnsafePointer<CChar>, _ size: Int) -> Int {
		var meta = meta
		let e = meta + size
		let strtitle = "StreamTitle='"
		let strtitleLen = strtitle.utf8.count
		while meta < e {
			if memcmp(meta, strtitle, strtitleLen) == 0 {
				meta += strtitleLen
				var substrEnd = meta
				while substrEnd < e - 1 && (substrEnd[0] != 0x27 || substrEnd[1] != 0x3B) { // ' ;
					substrEnd += 1
				}
				if substrEnd >= e {
					return -1 // end of string not found
				}
				let s = substrEnd - meta
				// On the heap: metadata can run to 4080 bytes, past the stack
				// frame size the build allows.
				let titleBuf = UnsafeMutablePointer<CChar>.allocate(capacity: s + 1)
				defer { titleBuf.deallocate() }
				memcpy(titleBuf, meta, s)
				titleBuf[s] = 0

				if let tit = strstr(titleBuf, " - ") {
					tit[0] = 0
					var titPtr = tit + 3

					if strncmp(titPtr, "text=\"", 6) == 0 { // Hack for a certain stream
						let titfirst = titPtr + 6
						if let titlast = strchr(titfirst, 0x22) { // "
							titlast[0] = 0
						}
						titPtr = titfirst
					}

					let newTitle = String(cString: titPtr)
					let newArtist = String(cString: titleBuf)
					if title == nil || title!.caseInsensitiveCompare(newTitle) != .orderedSame {
						title = guess_encoding_of_string(titPtr)
						gotmetadata = true
					}
					if artist == nil || artist!.caseInsensitiveCompare(newArtist) != .orderedSame {
						artist = guess_encoding_of_string(titleBuf)
						gotmetadata = true
					}
				} else {
					let newTitle = String(cString: titleBuf)
					if title == nil || title!.caseInsensitiveCompare(newTitle) != .orderedSame {
						artist = ""
						title = guess_encoding_of_string(titleBuf)
						gotmetadata = true
					}
				}
				return 0
			}
			while meta < e && meta[0] != 0x3B { // ;
				meta += 1
			}
			if meta < e {
				meta += 1
			}
		}
		return -1
	}

	// MARK: - Header parsing

	private func parseHeader(_ p: UnsafePointer<UInt8>, _ e: UnsafePointer<UInt8>, _ key: UnsafeMutablePointer<UInt8>, _ keysize: Int, _ value: UnsafeMutablePointer<UInt8>, _ valuesize: Int) -> UnsafePointer<UInt8> {
		var v = p
		let keysize = keysize - 1
		let valuesize = valuesize - 1
		key[0] = 0
		value[0] = 0
		// find :
		while v < e && v[0] != 0x0d && v[0] != 0x0a && v[0] != 0x3a {
			v += 1
		}
		if v >= e || v[0] != 0x3a {
			// skip linebreaks
			while v < e && (v[0] == 0x0d || v[0] == 0x0a) {
				v += 1
			}
			return v
		}
		// copy key
		var sz = v - p
		sz = min(keysize, sz)
		memcpy(key, p, sz)
		key[sz] = 0

		// skip whitespace
		v += 1
		while v < e && (v[0] == 0x20 || v[0] == 0x08) {
			v += 1
		}
		if v < e && (v[0] == 0x0d || v[0] == 0x0a) {
			// skip linebreaks
			while v < e && (v[0] == 0x0d || v[0] == 0x0a) {
				v += 1
			}
			return v
		}
		let p2 = v

		// find linebreak
		while v < e && v[0] != 0x0d && v[0] != 0x0a {
			v += 1
		}

		// copy value
		sz = v - p2
		sz = min(valuesize, sz)
		memcpy(value, p2, sz)
		value[sz] = 0

		return v
	}

	private func contentHeaderHandler(_ ptr: UnsafePointer<UInt8>, _ size: Int, _ endOfHeaders: inout Bool) -> Int {
		var p = ptr
		let end = p + size
		let key = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
		let value = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
		defer {
			key.deallocate()
			value.deallocate()
		}

		if length == 0 {
			length = -1
		}

		while p < end {
			if p <= end - 4 {
				if memcmp(p, "\r\n\r\n", 4) == 0 {
					p += 4
					endOfHeaders = true
					return p - ptr
				}
			}
			// skip linebreaks
			while p < end && (p[0] == 0x0d || p[0] == 0x0a) {
				p += 1
			}
			p = parseHeader(p, end, key, 256, value, 256)

			let keyStr = String(cString: key)
			let valueStr = String(cString: value)
			if keyStr.caseInsensitiveCompare("Content-Type") == .orderedSame {
				contentType = guess_encoding_of_string(value)
			} else if keyStr.caseInsensitiveCompare("Content-Length") == .orderedSame {
				length = Int64(valueStr) ?? 0
			} else if keyStr.caseInsensitiveCompare("icy-name") == .orderedSame {
				title = guess_encoding_of_string(value)
				gotmetadata = true
			} else if keyStr.caseInsensitiveCompare("icy-genre") == .orderedSame {
				genre = guess_encoding_of_string(value)
				gotmetadata = true
			} else if keyStr.caseInsensitiveCompare("icy-metaint") == .orderedSame {
				icyMetaint = Int(UInt32(valueStr) ?? 0)
				waitMeta = icyMetaint
			} else if keyStr.caseInsensitiveCompare("icy-url") == .orderedSame {
				album = guess_encoding_of_string(value)
				gotmetadata = true
			}

			// for icy streams, reset length
			if keyStr.lowercased().hasPrefix("icy-") {
				length = -1
				continuousStream = true
			}
		}
		if !icyheader {
			gotsomeheader = true
		}
		return p - ptr
	}

	private func handleICYHeaders(_ httpResponseData: Data) -> Int {
		var avail = httpResponseData.count
		if avail == 0 { return 0 }

		return httpResponseData.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
			var ptr = raw.bindMemory(to: UInt8.self).baseAddress!
			var consumed = 0

			// Check if that's ICY
			if !icyheader && avail >= 10 && memcmp(ptr, "ICY 200 OK", 10) == 0 {
				ptr += 10
				avail -= 10
				consumed += 10

				icyheader = true
				continuousStream = true

				// Check for termination marker
				if avail >= 4 && memcmp(ptr, "\r\n\r\n", 4) == 0 {
					gotheader = true
					return consumed + 4
				}

				// Skip remaining linebreaks
				while avail > 0 && (ptr[0] == 0x0d || ptr[0] == 0x0a) {
					avail -= 1
					ptr += 1
					consumed += 1
				}
			}

			if icyheader {
				if nheaderpackets > 10 {
					icyMetaint = 0
					waitMeta = 0
					gotheader = true
				} else if avail > 0 {
					nheaderpackets += 1

					var end = false
					let headerConsumed = contentHeaderHandler(ptr, avail, &end)
					avail -= headerConsumed
					ptr += headerConsumed
					consumed += headerConsumed
					gotheader = end || (avail != 0)
				}
			} else {
				gotheader = true
			}

			return consumed
		}
	}

	private func handleICYMetadata(_ avail: Int, _ ptr: UnsafePointer<UInt8>, _ error: inout Bool) -> Int {
		var avail = avail
		var ptr = ptr
		let size = avail
		while icyMetaint > 0 {
			if metadataSize > 0 {
				if metadataSize > metadataHaveSize {
					var sz = metadataSize - metadataHaveSize
					sz = min(sz, avail)
					let space = MAX_METADATA - metadataHaveSize
					let copysize = min(space, sz)
					if copysize > 0 {
						memcpy(metadataBuffer + metadataHaveSize, ptr, copysize)
					}
					avail -= sz
					ptr += sz
					metadataHaveSize += sz
				}
				if metadataSize == metadataHaveSize {
					let sz = metadataSize
					metadataSize = 0
					metadataHaveSize = 0
					if parseShoutcastMeta(metadataBuffer, sz) < 0 {
						metadataSize = 0
						metadataHaveSize = 0
						waitMeta = 0
						icyMetaint = 0
						break
					}
				}
			}
			if waitMeta < avail {
				// read bytes remaining until metadata block
				let res1 = dataWriteWrapper(ptr, waitMeta)
				if res1 != waitMeta {
					error = true
					return 0
				}
				avail -= res1
				ptr += res1
				let sz = Int(ptr[0]) * 16
				if sz > MAX_METADATA {
					ptr += sz
					metadataSize = 0
					metadataHaveSize = 0
					waitMeta = 0
					icyMetaint = 0
					break
				}
				ptr += 1
				metadataSize = sz
				metadataHaveSize = 0
				waitMeta = icyMetaint
				avail -= 1
			}
			if (metadataSize == 0 || avail == 0) && waitMeta >= avail {
				break
			}
		}
		return size - avail
	}

	private func httpDataWrite(_ data: Data) -> Int {
		let size = data.count
		var avail = size

		mutex.lock()
		lastReadTime = Date()
		mutex.unlock()

		// Check for abort
		if needAbort {
			status = .aborted
			return 0
		}

		return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
			var ptr = raw.bindMemory(to: UInt8.self).baseAddress!

			// Process the in-stream headers, if present
			if !gotheader {
				let consumed = handleICYHeaders(data)
				avail -= consumed
				ptr += consumed
				if avail == 0 {
					return size
				}
			}

			mutex.lock()
			if status == .initial && gotheader {
				status = .reading
			}
			mutex.unlock()

			var error = false
			let consumed = handleICYMetadata(avail, ptr, &error)
			if error {
				return 0
			}
			avail -= consumed
			ptr += consumed

			// The remaining bytes are the normal stream, without metadata or headers
			if avail > 0 {
				let res = dataWriteWrapper(ptr, avail)
				avail -= res
				waitMeta -= res
			}
			return size - avail
		}
	}

	// MARK: - Reset

	private func transportReset() {
		gotheader = false
		icyheader = false
		gotsomeheader = false
		metadataSize = 0
		metadataHaveSize = 0
		nheaderpackets = 0
		icyMetaint = 0
		waitMeta = 0
	}

	private func streamReset() {
		transportReset()
		remaining = 0
		skipbytes = 0
		retryOverlapClear()
	}

	private func clearStreamMetadata() {
		album = ""
		artist = ""
		title = ""
		genre = ""
	}

	private func scheduleRetryLocked() {
		if status == .aborted {
			return
		}
		retryAttempts += 1
		if retryAttempts > RETRY_MAX_ATTEMPTS {
			httpLog.error("Giving up after \(RETRY_MAX_ATTEMPTS, privacy: .public) reconnects")
			status = .aborted
			dataTask?.cancel()
			return
		}
		let delay = retryAttempts == 1 ? 0 : min(RETRY_DELAY_INITIAL * pow(2, Double(retryAttempts - 2)), RETRY_DELAY_MAX)
		retryNotBefore = Date().addingTimeInterval(delay)

		if continuousStream || length < 0 {
			if retryOverlapSize > 0 {
				retryOverlapRollbackCandidatesLocked()
				if retryOverlapSize > 0 {
					retryOverlapOffset = 0
					retryOverlapMatched = false
				}
			} else {
				retryOverlapSnapshotLocked()
			}
		}
		status = .retry
	}

	// MARK: - Worker thread

	@objc private func urlSessionThreadEntry(_ info: Any?) {
		autoreleasepool {
			// Create URLSession configuration
			let config = URLSessionConfiguration.default
			config.timeoutIntervalForRequest = 10
			config.requestCachePolicy = .reloadIgnoringLocalCacheData

			// Create delegate queue
			let delegateQueue = OperationQueue()
			delegateQueue.name = "org.cogx.cog.httpsource"
			delegateQueue.maxConcurrentOperationCount = 1 // Ensure serial operation
			delegateQueue.qualityOfService = .userInitiated

			// Create session with self as delegate
			session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)

			mutex.lock()
			length = -1
			if needAbort {
				status = .aborted
				mutex.unlock()
				session?.invalidateAndCancel()
				return
			}
			status = .initial
			mutex.unlock()

			// Start initial request
			startRequest()

			// Run the thread loop to handle seeks and retries
			while true {
				mutex.lock()
				if status == .retry, let retryNotBefore, Date() < retryNotBefore {
					// Backing off before the next reconnect
				} else if status == .seek || status == .retry {
					let retrying = status == .retry
					skipbytes = 0
					status = .initial
					retryNotBefore = nil
					bytesSinceConnect = 0
					if !retrying {
						retryAttempts = 0
					}

					if let dataTask {
						dataTask.cancel()
						self.dataTask = nil
					}

					if retrying {
						transportReset()
					} else if length < 0 {
						// icy -- need full restart
						streamReset()
						pos = 0
						contentType = nil
						seektoend = false
					}

					startRequest()
				}

				if status == .finished || status == .aborted {
					mutex.unlock()
					break
				}
				mutex.unlock()

				usleep(10000) // 10ms sleep to reduce CPU usage
			}

			session?.finishTasksAndInvalidate()
		}
	}

	private func startRequest() {
		redirectsRemaining = 10

		guard let sourceURL else { return }
		let request = NSMutableURLRequest(url: sourceURL)
		request.httpMethod = "GET"

		// Add ICY metadata request header
		request.setValue("1", forHTTPHeaderField: "Icy-Metadata")

		// Set User-Agent
		let version = Bundle.main.infoDictionary?[kCFBundleVersionKey as String] ?? ""
		request.setValue("Cog/\(version)", forHTTPHeaderField: "User-Agent")

		// Set timeout
		request.timeoutInterval = 10

		// Add Range header if seeking and we have content length
		let requestPos = pos + Int64(remaining)
		if requestPos > 0 && length > 0 {
			request.setValue("bytes=\(requestPos)-", forHTTPHeaderField: "Range")
		}

		// Create and start new task
		guard let session else { return }
		let task = session.dataTask(with: request as URLRequest)
		dataTask = task
		task.resume()

		// Update last read time
		lastReadTime = Date()
	}

	// MARK: - URLSession delegates

	func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
		mutex.lock()

		if dataTask != self.dataTask {
			mutex.unlock()
			completionHandler(.cancel)
			return
		}

		guard let httpResponse = response as? HTTPURLResponse else {
			mutex.unlock()
			completionHandler(.allow)
			return
		}

		// An error response's body is not the stream. Cancelling fails the open,
		// or schedules a reconnect if the stream was already playing.
		if httpResponse.statusCode >= 300 {
			httpLog.error("HTTP status \(httpResponse.statusCode, privacy: .public)")
			mutex.unlock()
			completionHandler(.cancel)
			return
		}
		let headers = httpResponse.allHeaderFields

		// Check for ICY response
		if let contentType = httpResponse.mimeType,
		   contentType.hasPrefix("audio/x-scpls") ||
			contentType.hasPrefix("audio/mpegurl") ||
			contentType.hasPrefix("application/x-scpls") {
			// Likely ICY stream, handle specially
			mutex.unlock()
			completionHandler(.allow)
			return
		}

		// Process HTTP headers using existing logic
		var headerBlock = Data()
		for (key, value) in headers {
			guard let key = key as? String, let value = value as? String else { continue }
			headerBlock.append(key.data(using: .utf8) ?? Data())
			headerBlock.append(": ".data(using: .utf8)!)
			headerBlock.append(value.data(using: .utf8) ?? Data())
			headerBlock.append("\r\n".data(using: .utf8)!)
		}
		headerBlock.append("\r\n".data(using: .utf8)!)

		// Process the header block
		var end = false
		headerBlock.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
			_ = contentHeaderHandler(raw.bindMemory(to: UInt8.self).baseAddress!, headerBlock.count, &end)
		}

		gotheader = true
		if status == .initial {
			status = .reading
		}

		mutex.unlock()

		completionHandler(.allow)
	}

	func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
		mutex.lock()
		let stale = (dataTask != self.dataTask || needAbort)
		if !stale {
			bytesSinceConnect += data.count
			if bytesSinceConnect >= RETRY_RESET_BYTES {
				retryAttempts = 0
			}
		}
		mutex.unlock()

		if stale {
			return
		}

		_ = httpDataWrite(data)
	}

	func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
		mutex.lock()

		if task != dataTask {
			mutex.unlock()
			return
		}

		let transferStarted = gotheader || pos > 0 || remaining > 0
		if needAbort {
			status = .aborted
		} else if status == .seek || status == .retry {
			// Preserve an explicitly requested restart until the worker thread handles it.
		} else if error != nil {
			if transferStarted {
				scheduleRetryLocked()
			} else {
				status = .aborted
			}
		} else {
			if continuousStream && transferStarted {
				scheduleRetryLocked()
			} else if status == .reading || status == .initial {
				status = .finished
			}
		}

		dataTask = nil

		mutex.unlock()
	}

	func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
		if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
			let sslVerify = !UserDefaults.standard.bool(forKey: "allowInsecureSSL")

			if !sslVerify {
				// Allow insecure SSL
				if let trust = challenge.protectionSpace.serverTrust {
					let credential = URLCredential(trust: trust)
					completionHandler(.useCredential, credential)
				} else {
					completionHandler(.performDefaultHandling, nil)
				}
				return
			} else {
				// Verify SSL properly
				var result = SecTrustResultType.invalid
				if let serverTrust = challenge.protectionSpace.serverTrust {
					if let exceptions = SecTrustCopyExceptions(serverTrust) {
						SecTrustSetExceptions(serverTrust, exceptions)
					}
					var error: CFError?
					if SecTrustEvaluateWithError(serverTrust, &error) {
						result = .proceed
					} else {
						result = .otherError
					}
				}

				if result == .proceed || result == .unspecified {
					if let trust = challenge.protectionSpace.serverTrust {
						let credential = URLCredential(trust: trust)
						completionHandler(.useCredential, credential)
					} else {
						completionHandler(.performDefaultHandling, nil)
					}
					return
				} else {
					completionHandler(.cancelAuthenticationChallenge, nil)
					return
				}
			}
		}

		// Default handling for other authentication types
		completionHandler(.performDefaultHandling, nil)
	}

	func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
		if redirectsRemaining > 0 {
			redirectsRemaining -= 1
			completionHandler(request)
		} else {
			completionHandler(nil)
		}
	}

	// MARK: - CogSource

	func open(_ url: URL) -> Bool {
		sourceURL = url

		if !allocateBuffers() {
			return false
		}

		needAbort = false

		status = .unstarted

		pos = 0
		length = 0
		remaining = 0
		skipbytes = 0

		nheaderpackets = 0
		contentType = nil
		session = nil
		dataTask = nil
		lastReadTime = nil
		icyMetaint = 0
		waitMeta = 0

		metadataBuffer.initialize(repeating: 0, count: MAX_METADATA)
		metadataSize = 0
		metadataHaveSize = 0

		needAbort = false
		if interruptRequested {
			needAbort = true
			status = .aborted
			return false
		}

		album = ""
		artist = ""
		title = ""
		genre = ""
		gotmetadata = false

		seektoend = false
		gotheader = false
		icyheader = false
		gotsomeheader = false
		continuousStream = false
		retryOverlapClear()
		retryAttempts = 0
		retryNotBefore = nil
		bytesSinceConnect = 0

		Thread.detachNewThreadSelector(#selector(urlSessionThreadEntry(_:)), toTarget: self, with: nil)

		// Wait for transfer to at least start
		while status == .unstarted {
			usleep(3000)
		}

		// Now wait for it to either begin streaming, or complete if file is small enough to fit in the buffer
		while status != .reading &&
			status != .finished &&
			status != .aborted &&
			dataTask == nil {
			usleep(3000)
		}

		// Wait for the headers
		while status != .finished &&
			status != .aborted &&
			!gotheader {
			usleep(3000)
		}

		if dataTask == nil && status != .finished {
			return false
		}

		return true
	}

	func mimeType() -> String? {
		return contentType
	}

	func hasMetadata() -> Bool {
		let ret = gotmetadata
		gotmetadata = false
		return ret
	}

	func metadata() -> [AnyHashable: Any]? {
		var dict: [String: String] = [:]
		if let genre { dict["genre"] = genre }
		if let album { dict["album"] = album }
		if let artist { dict["artist"] = artist }
		if let title { dict["title"] = title }
		return dict
	}

	func seekable() -> Bool {
		return length > 0
	}

	func seek(_ position: Int, whence: Int32) -> Bool {
		seektoend = false
		var position = position
		var whence = whence
		if whence == SEEK_END {
			if position == 0 {
				seektoend = true
				return true
			}
			return false
		}
		mutex.lock()
		if whence == SEEK_CUR {
			whence = SEEK_SET
			position = Int(pos) + position
		}
		if whence == SEEK_SET {
			if pos == Int64(position) {
				skipbytes = 0
				mutex.unlock()
				return true
			} else if pos < Int64(position) && pos + Int64(bufferSize) > Int64(position) {
				skipbytes = Int64(position) - pos
				mutex.unlock()
				return true
			} else if pos - Int64(position) >= 0 && pos - Int64(position) <= Int64(bufferSize) - Int64(remaining) {
				skipbytes = 0
				remaining += Int(pos - Int64(position))
				pos = Int64(position)
				mutex.unlock()
				return true
			}
		}
		// Reset stream and start over
		streamReset()
		pos = Int64(position)
		status = .seek

		mutex.unlock()
		return true
	}

	func tell() -> Int {
		if seektoend {
			return Int(length)
		}
		return Int(pos + skipbytes)
	}

	func read(_ ptr: UnsafeMutableRawPointer?, amount: Int) -> Int {
		guard let rawPtr = ptr else { return 0 }
		var ptr = rawPtr.bindMemory(to: UInt8.self, capacity: amount)
		var sz = amount
		while sz > 0 {
			mutex.lock()

			let skip = min(Int64(remaining), skipbytes)
			if skip > 0 {
				pos += skip
				remaining -= Int(skip)
				skipbytes -= skip
			}

			var readable = remaining
			if retryOverlapSize > 0 && !retryOverlapMatched && retryOverlapCandidateBytes > 0 {
				let trusted = retryOverlapTail - pos
				if trusted > 0 {
					readable = Int(min(Int64(readable), trusted))
				} else {
					let candidateLimit = retryOverlapCandidateLimit()
					if retryOverlapCandidateBytes >= candidateLimit {
						retryOverlapClear()
						readable = remaining
					} else {
						readable = 0
					}
				}
			}

			let terminal = status == .finished || status == .aborted
			if (readable == 0 || skipbytes > 0) && !terminal {
				if status == .reading {
					let sec = Date().timeIntervalSince(lastReadTime ?? Date())
					if sec > TIMEOUT {
						scheduleRetryLocked()
						mutex.unlock()
						clearStreamMetadata()
						usleep(3000)
						continue
					}
				}
				mutex.unlock()
				usleep(3000)
				continue
			}

			if readable <= 0 {
				mutex.unlock()
				break
			}

			let cp = min(sz, readable)
			let readpos = Int(pos & bufferMask)
			var part1 = bufferSize - readpos
			part1 = min(part1, cp)
			memcpy(ptr, buffer! + readpos, part1)
			remaining -= part1
			pos += Int64(part1)
			sz -= part1
			ptr += part1
			let cp2 = cp - part1
			if cp2 > 0 {
				memcpy(ptr, buffer!, cp2)
				remaining -= cp2
				pos += Int64(cp2)
				sz -= cp2
				ptr += cp2
			}
			mutex.unlock()
		}
		if status == .aborted {
			return 0
		}
		return amount - sz
	}

	func close() {
		needAbort = true
		contentType = nil
		mutex.lock()
		status = .aborted
		mutex.unlock()
		dataTask?.cancel()
		while dataTask != nil {
			usleep(3000)
		}
	}

	func url() -> URL! {
		return sourceURL
	}

	@objc class func schemes() -> [Any] {
		return ["http", "https"]
	}

	func interrupt() {
		interruptRequested = true

		mutex.lock()
		needAbort = true
		contentType = nil
		status = .aborted
		let task = dataTask
		mutex.unlock()

		task?.cancel()
	}
}
