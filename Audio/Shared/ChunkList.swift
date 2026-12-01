//
//  ChunkList.swift
//  CogAudio Framework
//
//  Created by Christopher Snowhill on 2/5/22.
//  Copyright 2022 Christopher Snowhill. All rights reserved.
//

@_implementationOnly import CogAudioEngineInternal
import Accelerate
import CoreAudio
import Foundation

private var kChunkListContext = 0

@objc(ChunkList)
public class ChunkList: NSObject {
	private var chunkList: [AudioChunk] = []
	private let listLock = NSLock()

	private var inAdder = false
	private var inRemover = false
	private var inConverter = false
	private var stopping = false

	// For format converter
	private var dsd2pcm: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
	private var dsd2pcmCount = 0
	private var dsd2pcmLatency = 0

	private var observersRegistered = false
	private var halveDSDVolume = false
	private var outputDSDAsDoP = false
	private var dsdDoPHasPendingFrame = false
	private let dsdDoPPendingFrame = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
	private var dsdDoPMarker: UInt8 = 0x05

	private var enableHDCD = false
	private var hdcdDecoder: UnsafeMutablePointer<hdcd_state_stereo_t>?

	private var formatRead = false

	private var inputFormat = AudioStreamBasicDescription()
	private var floatFormat = AudioStreamBasicDescription()

	private var inputChannelConfig: UInt32 = 0
	private var inputLossless = false

	private var tempData: UnsafeMutablePointer<UInt8>?
	private var tempDataSize = 0

	public override init() {
		super.init()
		dsdDoPPendingFrame.initialize(repeating: 0, count: 32)
	}

	deinit {
		stopping = true
		while inAdder || inRemover || inConverter {
			usleep(500)
		}
		removeObservers()
		if let hdcdDecoder {
			hdcdDecoder.deallocate()
		}
		releaseDSD2PCM()
		tempData?.deallocate()
		dsdDoPPendingFrame.deallocate()
	}

	private func releaseDSD2PCM() {
		if let dsd2pcm, dsd2pcmCount > 0 {
			for i in 0..<dsd2pcmCount {
				dsd2pcm_free(dsd2pcm[i])
				dsd2pcm[i] = nil
			}
			dsd2pcm.deallocate()
		}
		dsd2pcm = nil
		dsd2pcmCount = 0
		dsd2pcmLatency = 0
	}

	// MARK: - Observers

	private func addObservers() {
		if !observersRegistered {
			halveDSDVolume = false
			enableHDCD = false

			UserDefaults.standard.addObserver(self, forKeyPath: "halveDSDVolume", options: [.initial, .new], context: &kChunkListContext)
			UserDefaults.standard.addObserver(self, forKeyPath: "enableHDCD", options: [.initial, .new], context: &kChunkListContext)

			observersRegistered = true
		}
	}

	private func removeObservers() {
		if observersRegistered {
			UserDefaults.standard.removeObserver(self, forKeyPath: "halveDSDVolume", context: &kChunkListContext)
			UserDefaults.standard.removeObserver(self, forKeyPath: "enableHDCD", context: &kChunkListContext)

			observersRegistered = false
		}
	}

	public override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
		if context != &kChunkListContext {
			super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
			return
		}

		if keyPath == "halveDSDVolume" {
			halveDSDVolume = UserDefaults.standard.bool(forKey: "halveDSDVolume")
		} else if keyPath == "enableHDCD" {
			enableHDCD = UserDefaults.standard.bool(forKey: "enableHDCD")
		}
	}

	// MARK: - Public

	@objc public func reset() {
		listLock.lock()
		chunkList.removeAll()
		dsdDoPHasPendingFrame = false
		dsdDoPMarker = 0x05
		listLock.unlock()
	}

	@objc(setOutputDSDAsDoP:)
	public func setOutputDSDAsDoP(_ enabled: Bool) {
		listLock.lock()
		defer { listLock.unlock() }
		if outputDSDAsDoP == enabled {
			return
		}
		outputDSDAsDoP = enabled
		formatRead = false
		dsdDoPHasPendingFrame = false
		dsdDoPMarker = 0x05
		releaseDSD2PCM()
	}

	@objc public func isEmpty() -> Bool {
		listLock.lock()
		let empty = chunkList.isEmpty
		listLock.unlock()
		return empty
	}

	@objc(addChunk:)
	public func add(_ chunk: AudioChunk) {
		if stopping { return }

		inAdder = true

		listLock.lock()
		chunkList.append(chunk)
		listLock.unlock()

		inAdder = false
	}

	@objc(removeSamplesAsFloat32:)
	public func removeSamples(asFloat32 maxFrameCount: Int) -> AudioChunk {
		if stopping {
			return AudioChunk()
		}

		listLock.lock()
		defer { listLock.unlock() }
		inRemover = true
		if chunkList.isEmpty {
			inRemover = false
			return AudioChunk()
		}
		let chunk = chunkList[0]
		if chunk.frameCount() <= maxFrameCount {
			chunkList.removeFirst()
			inRemover = false
			return convertChunk(chunk)
		}
		let streamTimestamp = chunk.streamTimestamp
		let removedData = chunk.removeSamples(maxFrameCount)
		let ret = AudioChunk()
		ret.format = chunk.format
		ret.channelConfig = chunk.channelConfig
		ret.lossless = chunk.lossless
		ret.dsdDoPReverseBits = chunk.dsdDoPReverseBits
		ret.streamTimestamp = streamTimestamp
		ret.streamTimeRatio = chunk.streamTimeRatio
		ret.assign(removedData)
		if chunk.resetForward {
			ret.resetForward = true
			chunk.resetForward = false
		}
		inRemover = false
		return convertChunk(ret)
	}

	// MARK: - Conversion

	private func convertChunk(_ inChunk: AudioChunk) -> AudioChunk {
		if stopping { return AudioChunk() }

		inConverter = true
		defer { inConverter = false }

		let chunkFormat = inChunk.format
		if inChunk.frameCount() == 0 ||
			(chunkFormat.mFormatFlags == kAudioFormatFlagsNativeFloatPacked &&
				chunkFormat.mBitsPerChannel == 32) {
			return inChunk
		}

		let chunkConfig = inChunk.channelConfig
		let chunkLossless = inChunk.lossless
		let formatChanged = withUnsafePointer(to: chunkFormat) { a in
			withUnsafePointer(to: inputFormat) { b in
				memcmp(a, b, MemoryLayout<AudioStreamBasicDescription>.size) != 0
			}
		}
		if !formatRead || formatChanged ||
			chunkConfig != inputChannelConfig || chunkLossless != inputLossless {
			formatRead = true
			inputFormat = chunkFormat
			inputChannelConfig = chunkConfig
			inputLossless = chunkLossless

			let isFloat = (inputFormat.mFormatFlags & kAudioFormatFlagIsFloat) != 0
			if (!isFloat && !(inputFormat.mBitsPerChannel >= 1 && inputFormat.mBitsPerChannel <= 32)) ||
				(isFloat && !(inputFormat.mBitsPerChannel == 32 || inputFormat.mBitsPerChannel == 64)) {
				return AudioChunk()
			}

			// The decoder treats whatever reaches it as 16-bit stereo, so one
			// left from a CD rip would garble the next format (DSD after a
			// track switched in place became static).
			if let hdcdDecoder {
				hdcdDecoder.deallocate()
				self.hdcdDecoder = nil
			}
			// These are really placeholders, as we're doing everything internally now
			if inputLossless &&
				inputFormat.mBitsPerChannel == 16 &&
				inputFormat.mChannelsPerFrame == 2 &&
				inputFormat.mSampleRate == 44100 {
				// possibly HDCD, run through decoder
				addObservers()
				let hdcd = UnsafeMutablePointer<hdcd_state_stereo_t>.allocate(capacity: 1)
				hdcd.initialize(to: hdcd_state_stereo_t())
				hdcd_reset_stereo(hdcd, 44100)
				hdcdDecoder = hdcd
			}

			floatFormat = inputFormat
			floatFormat.mFormatFlags = kAudioFormatFlagsNativeFloatPacked
			floatFormat.mBitsPerChannel = 32
			floatFormat.mBytesPerFrame = (32 / 8) * floatFormat.mChannelsPerFrame
			floatFormat.mBytesPerPacket = floatFormat.mBytesPerFrame * floatFormat.mFramesPerPacket

			if inputFormat.mBitsPerChannel == 1 {
				dsdDoPHasPendingFrame = false
				dsdDoPMarker = 0x05
				if outputDSDAsDoP && inputFormat.mChannelsPerFrame <= 32 {
					floatFormat.mSampleRate *= 1.0 / 16.0
					releaseDSD2PCM()
				} else {
					// Decimate this for speed
					floatFormat.mSampleRate *= 1.0 / 8.0
					releaseDSD2PCM()
					dsd2pcmCount = Int(floatFormat.mChannelsPerFrame)
					let array = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: dsd2pcmCount)
					array.initialize(repeating: nil, count: dsd2pcmCount)
					array[0] = dsd2pcm_alloc()
					dsd2pcmLatency = Int(dsd2pcm_latency(array[0]))
					for i in 1..<dsd2pcmCount {
						array[i] = dsd2pcm_dup(array[0])
					}
					dsd2pcm = array
				}
			}
		}

		var samplesRead = inChunk.frameCount()

		if samplesRead == 0 {
			return AudioChunk()
		}

		var isFloat = (inputFormat.mFormatFlags & kAudioFormatFlagIsFloat) != 0
		var isUnsigned = !isFloat && (inputFormat.mFormatFlags & kAudioFormatFlagIsSignedInteger) == 0
		var bitsPerSample = Int(inputFormat.mBitsPerChannel)
		let isBigEndian = (inputFormat.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0

		let streamTimestamp = inChunk.streamTimestamp

		let inputData = inChunk.removeSamples(samplesRead)

		let sizeFactor = 3
		let newSize = samplesRead * Int(floatFormat.mBytesPerPacket) * sizeFactor + 64
		if tempData == nil || tempDataSize < newSize {
			tempDataSize = newSize
			if let p = realloc(tempData, newSize) {
				tempData = p.bindMemory(to: UInt8.self, capacity: newSize)
			}
		}
		guard let tempData else { return AudioChunk() }

		// double buffer system, with alignment
		let bufferAdderBase = (samplesRead * Int(floatFormat.mBytesPerPacket) + 31) & ~31

		var bytesReadFromInput = samplesRead * Int(inputFormat.mBytesPerPacket)

		var inputBuffer = UnsafeMutablePointer<UInt8>(mutating: (inputData as NSData).bytes.bindMemory(to: UInt8.self, capacity: inputData.count))
		var inputChanged = false

		var hdcdSustained = false
		var gain: Float = 1.0

		// The 16-bit path, reached directly or after a disabled HDCD decoder
		// discards its output (the old goto process16bit).
		func process16bit() {
			samplesRead = bytesReadFromInput / 2
			let bufferAdder = (inputBuffer == tempData) ? bufferAdderBase : 0
			if isUnsigned {
				if !inputChanged {
					memcpy(tempData + bufferAdder, inputBuffer, samplesRead * 2)
					inputBuffer = tempData + bufferAdder
				}
				convert_u16_to_s16(UnsafeMutableRawPointer(inputBuffer).assumingMemoryBound(to: Int16.self), samplesRead)
			}
			let bufferAdder2 = (inputBuffer == tempData) ? bufferAdderBase : 0
			let outF = (UnsafeMutableRawPointer(tempData) + bufferAdder2).assumingMemoryBound(to: Float.self)
			vDSP_vflt16(UnsafeRawPointer(inputBuffer).assumingMemoryBound(to: Int16.self), 1, outF, 1, vDSP_Length(samplesRead))
			var scale = Float(1 << 15)
			vDSP_vsdiv(outF, 1, &scale, outF, 1, vDSP_Length(samplesRead))
			bitsPerSample = 32
			bytesReadFromInput = samplesRead * MemoryLayout<Float>.size
			isUnsigned = false
			isFloat = true
			inputBuffer = tempData + bufferAdder2
			inputChanged = true
		}

		if bytesReadFromInput > 0 && isBigEndian {
			// Time for endian swap!
			memcpy(tempData, inputBuffer, bytesReadFromInput)
			convert_be_to_le(tempData, Int(inputFormat.mBitsPerChannel), bytesReadFromInput)
			inputBuffer = tempData
			inputChanged = true
		}

		if bytesReadFromInput > 0 && isFloat && bitsPerSample == 64 {
			// Time for precision loss from weird inputs
			let bufferAdder = (inputBuffer == tempData) ? bufferAdderBase * 2 : 0
			samplesRead = bytesReadFromInput / MemoryLayout<Double>.size
			convert_f64_to_f32((UnsafeMutableRawPointer(tempData) + bufferAdder).assumingMemoryBound(to: Float.self),
			                   UnsafeRawPointer(inputBuffer).assumingMemoryBound(to: Double.self), samplesRead)
			bytesReadFromInput = samplesRead * MemoryLayout<Float>.size
			inputBuffer = tempData + bufferAdder
			inputChanged = true
			bitsPerSample = 32
		}

		if bytesReadFromInput > 0 && !isFloat {
			if bitsPerSample == 1 {
				let bufferAdder = (inputBuffer == tempData) ? bufferAdderBase : 0
				samplesRead = bytesReadFromInput / Int(inputFormat.mBytesPerPacket)
				let outF = (UnsafeMutableRawPointer(tempData) + bufferAdder).assumingMemoryBound(to: Float.self)
				if outputDSDAsDoP && inputFormat.mChannelsPerFrame <= 32 {
					samplesRead = convert_dsd_to_dop_f32(outF, inputBuffer, samplesRead, Int(inputFormat.mChannelsPerFrame),
					                                     inChunk.dsdDoPReverseBits, dsdDoPPendingFrame, &dsdDoPHasPendingFrame, &dsdDoPMarker)
					bitsPerSample = 32
					bytesReadFromInput = samplesRead * Int(floatFormat.mBytesPerPacket)
					isFloat = true
					inputBuffer = tempData + bufferAdder
					inputChanged = true
				} else {
					convert_dsd_to_f32(outF, inputBuffer, samplesRead, Int(inputFormat.mChannelsPerFrame),
					                   inChunk.dsdDoPReverseBits, dsd2pcm)
					bitsPerSample = 32
					bytesReadFromInput = samplesRead * Int(floatFormat.mBytesPerPacket)
					isFloat = true
					inputBuffer = tempData + bufferAdder
					inputChanged = true
					addObservers()
					if halveDSDVolume {
						var scaleFactor: Float = 2.0
						vDSP_vsdiv(UnsafeRawPointer(inputBuffer).assumingMemoryBound(to: Float.self), 1, &scaleFactor,
						           UnsafeMutableRawPointer(inputBuffer).assumingMemoryBound(to: Float.self), 1,
						           vDSP_Length(bytesReadFromInput / MemoryLayout<Float>.size))
					}
				}
			} else if bitsPerSample <= 8 {
				samplesRead = bytesReadFromInput
				let bufferAdder = (inputBuffer == tempData) ? bufferAdderBase : 0
				let out16 = (UnsafeMutableRawPointer(tempData) + bufferAdder).assumingMemoryBound(to: Int16.self)
				if !isUnsigned {
					convert_s8_to_s16(out16, inputBuffer, samplesRead)
				} else {
					convert_u8_to_s16(out16, inputBuffer, samplesRead)
				}
				bitsPerSample = 16
				bytesReadFromInput = samplesRead * 2
				isUnsigned = false
				inputBuffer = tempData + bufferAdder
				inputChanged = true
			}
			if let hdcd = hdcdDecoder { // implied bits per sample is 16, produces 32 bit int scale
				samplesRead = bytesReadFromInput / 2
				let bufferAdder = (inputBuffer == tempData) ? bufferAdderBase : 0
				if isUnsigned {
					if !inputChanged {
						memcpy(tempData + bufferAdder, inputBuffer, samplesRead * 2)
						inputBuffer = tempData + bufferAdder
						inputChanged = true
					}
					convert_u16_to_s16(UnsafeMutableRawPointer(inputBuffer).assumingMemoryBound(to: Int16.self), samplesRead)
					isUnsigned = false
				}
				let bufferAdder2 = (inputBuffer == tempData) ? bufferAdderBase : 0
				let hdcdInput = (UnsafeMutableRawPointer(tempData) + bufferAdder2).assumingMemoryBound(to: Int32.self)
				convert_s16_to_hdcd_input(hdcdInput, UnsafeRawPointer(inputBuffer).assumingMemoryBound(to: Int16.self), samplesRead)
				hdcd_process_stereo(hdcd, hdcdInput, Int32(samplesRead / 2))
				if hdcd.pointee.channel.0.sustain != 0 && hdcd.pointee.channel.1.sustain != 0 {
					hdcdSustained = true
				}
				if enableHDCD {
					gain = 2.0
					bitsPerSample = 32
					bytesReadFromInput = samplesRead * 4
					isUnsigned = false
					inputBuffer = tempData + bufferAdder2
					inputChanged = true
				} else {
					// Discard the output of the decoder and process again
					process16bit()
				}
			} else if bitsPerSample <= 16 {
				process16bit()
			} else if bitsPerSample <= 24 {
				let bufferAdder = (inputBuffer == tempData) ? bufferAdderBase : 0
				samplesRead = bytesReadFromInput / 3
				let out32 = (UnsafeMutableRawPointer(tempData) + bufferAdder).assumingMemoryBound(to: Int32.self)
				if isUnsigned {
					convert_u24_to_s32(out32, inputBuffer, samplesRead)
				} else {
					convert_s24_to_s32(out32, inputBuffer, samplesRead)
				}
				bitsPerSample = 32
				bytesReadFromInput = samplesRead * 4
				isUnsigned = false
				inputBuffer = tempData + bufferAdder
				inputChanged = true
			}
			if !isFloat && bitsPerSample <= 32 {
				samplesRead = bytesReadFromInput / 4
				if isUnsigned {
					if !inputChanged {
						memcpy(tempData, inputBuffer, bytesReadFromInput)
						inputBuffer = tempData
					}
					convert_u32_to_s32(UnsafeMutableRawPointer(inputBuffer).assumingMemoryBound(to: Int32.self), samplesRead)
				}
				let bufferAdder = (inputBuffer == tempData) ? bufferAdderBase : 0 // vDSP functions expect aligned to four elements
				let outF = (UnsafeMutableRawPointer(tempData) + bufferAdder).assumingMemoryBound(to: Float.self)
				vDSP_vflt32(UnsafeRawPointer(inputBuffer).assumingMemoryBound(to: Int32.self), 1, outF, 1, vDSP_Length(samplesRead))
				var scale = Float(UInt64(1) << 31) / gain
				vDSP_vsdiv(outF, 1, &scale, outF, 1, vDSP_Length(samplesRead))
				bytesReadFromInput = samplesRead * MemoryLayout<Float>.size
				inputBuffer = tempData + bufferAdder
			}
		}

		let outChunk = AudioChunk()
		outChunk.format = floatFormat
		outChunk.channelConfig = inputChannelConfig
		outChunk.lossless = inputLossless
		outChunk.streamTimestamp = streamTimestamp
		outChunk.streamTimeRatio = inChunk.streamTimeRatio
		if hdcdSustained { outChunk.setHDCD() }
		if inChunk.resetForward {
			outChunk.resetForward = true
		}

		outChunk.assignSamples(inputBuffer, frameCount: bytesReadFromInput / Int(floatFormat.mBytesPerPacket))

		return outChunk
	}
}
