//
//  VisualizationController.swift
//  CogAudio Framework
//
//  Created by Christopher Snowhill on 2/12/22.
//  Copyright 2022 Christopher Snowhill. All rights reserved.
//

@_implementationOnly import CogAudioEngineInternal
import Accelerate
import Foundation

private let kStereoSeconds = 10.0

@objc(VisualizationController)
public class VisualizationController: NSObject {
	private let midiController: MIDIVisualizationController
	private var sineTimer: Timer?

	private var sampleRate: Double = 0
	private var latency: Double = 0
	private var fullLatency: Double = 0
	private var visAudio: UnsafeMutablePointer<Float>?
	private var visAudioCursor = 0
	private var visAudioSize = 0
	private var visSamplesPosted: UInt64 = 0
	private var ignoreLatency = true
	private var sinePhase = 0.0

	private var stereoConsumers = 0
	private var visStereo: UnsafeMutablePointer<Float>?
	private var visStereoCursor = 0
	private var visStereoFrames = 0

	private let lock = NSLock()

	private static let sharedController = VisualizationController()

	@objc(sharedController)
	public class func shared() -> VisualizationController {
		return sharedController
	}

	@objc(sharedMIDIController)
	public class func sharedMIDIController() -> MIDIVisualizationController {
		return shared().midiController
	}

	public override init() {
		midiController = MIDIVisualizationController(controller: NSObject())
		super.init()
		// Repoint now that self exists (the controller keeps a weak reference).
		midiController.controller = self

		sineTimer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
			guard let self else { return }
			self.sinePhase = fmod(self.sinePhase + (Double.pi / 90.0), Double.pi * 2.0)
		}
		RunLoop.main.add(sineTimer!, forMode: .common)
	}

	deinit {
		sineTimer?.invalidate()
		sineTimer = nil
		visStereo?.deallocate()
		visAudio?.deallocate()
	}

	@objc public func reset() {
		lock.lock()
		defer { lock.unlock() }
		latency = 0
		visAudioCursor = 0
		visSamplesPosted = 0
		ignoreLatency = true
		sinePhase = 0.0
		if let visAudio, visAudioSize > 0 {
			memset(visAudio, 0, MemoryLayout<Float>.size * visAudioSize)
		}
		visStereoCursor = 0
		if let visStereo, visStereoFrames > 0 {
			memset(visStereo, 0, MemoryLayout<Float>.size * 2 * visStereoFrames)
		}
	}

	// Sizes the stereo ring for the current rate while anyone listens, and
	// frees it otherwise. Called with self locked.
	private func updateStereoRing() {
		let frames = (stereoConsumers > 0 && sampleRate > 0) ? Int(sampleRate * kStereoSeconds) : 0
		if frames == visStereoFrames { return }
		visStereo?.deallocate()
		if frames > 0 {
			let buf = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
			buf.initialize(repeating: 0, count: frames * 2)
			visStereo = buf
			visStereoFrames = frames
		} else {
			visStereo = nil
			visStereoFrames = 0
		}
		visStereoCursor = 0
	}

	@objc public var wantsStereo: Bool {
		lock.lock()
		let wants = stereoConsumers > 0
		lock.unlock()
		return wants
	}

	@objc public func addStereoConsumer() {
		lock.lock()
		stereoConsumers += 1
		updateStereoRing()
		lock.unlock()
	}

	@objc public func removeStereoConsumer() {
		lock.lock()
		if stereoConsumers > 0 { stereoConsumers -= 1 }
		updateStereoRing()
		lock.unlock()
	}

	@objc public func postStereoVisPCM(_ inPCM: UnsafePointer<Float>, frames: Int32) {
		lock.lock()
		defer { lock.unlock() }
		if visStereoFrames == 0 { return }
		var frames = Int(frames)
		var framesRead = 0
		while frames > 0 {
			var framesToCopy = visStereoFrames - visStereoCursor
			if framesToCopy > frames { framesToCopy = frames }
			cblas_scopy(Int32(framesToCopy * 2), inPCM + framesRead * 2, 1, visStereo! + visStereoCursor * 2, 1)
			visStereoCursor += framesToCopy
			if visStereoCursor >= visStereoFrames { visStereoCursor -= visStereoFrames }
			frames -= framesToCopy
			framesRead += framesToCopy
		}
	}

	@objc public func copyHeardStereoPCM(_ outPCM: UnsafeMutablePointer<Float>, frames count: Int32, latencyOffset latency: Double) -> Int32 {
		var count = Int(count)
		if count <= 0 { return 0 }

		var framesRead = 0
		lock.lock()
		defer { lock.unlock() }
		if ignoreLatency || visStereo == nil || visStereoFrames == 0 || sampleRate == 0 { return 0 }
		var latencyFrames = Int(sampleRate * (self.latency + latency))
		if latencyFrames < 0 { latencyFrames = 0 }
		if latencyFrames > visStereoFrames { latencyFrames = visStereoFrames }
		var frames = count
		if latencyFrames + frames > visStereoFrames {
			frames = visStereoFrames - latencyFrames
		}
		var readCursor = visStereoCursor - latencyFrames - frames
		while readCursor < 0 { readCursor += visStereoFrames }
		while frames > 0 {
			var framesToRead = visStereoFrames - readCursor
			if framesToRead > frames { framesToRead = frames }
			cblas_scopy(Int32(framesToRead * 2), visStereo! + readCursor * 2, 1, outPCM + framesRead * 2, 1)
			framesRead += framesToRead
			readCursor += framesToRead
			frames -= framesToRead
			if readCursor >= visStereoFrames { readCursor -= visStereoFrames }
		}
		return Int32(framesRead)
	}

	@objc public func postSampleRate(_ sampleRate: Double) {
		lock.lock()
		defer { lock.unlock() }
		if self.sampleRate != sampleRate {
			self.sampleRate = sampleRate
			let newVisAudioSize = Int(sampleRate * 45.0)
			if let p = realloc(visAudio, newVisAudioSize * MemoryLayout<Float>.size), newVisAudioSize > 0 {
				let newBuf = p.bindMemory(to: Float.self, capacity: newVisAudioSize)
				if newVisAudioSize > visAudioSize {
					(newBuf + visAudioSize).initialize(repeating: 0, count: newVisAudioSize - visAudioSize)
				}
				visAudio = newBuf
				visAudioSize = newVisAudioSize
				visAudioCursor %= visAudioSize
			} else {
				visAudio?.deallocate()
				visAudio = nil
				visAudioSize = 0
			}
			updateStereoRing()
		}
	}

	@objc public func postVisPCM(_ inPCM: UnsafePointer<Float>, amount: Int32) {
		lock.lock()
		defer { lock.unlock() }
		if visAudioSize == 0 { return }
		var amount = Int(amount)
		var samplesRead = 0
		while amount > 0 {
			var amountToCopy = visAudioSize - visAudioCursor
			if amountToCopy > amount { amountToCopy = amount }
			cblas_scopy(Int32(amountToCopy), inPCM + samplesRead, 1, visAudio! + visAudioCursor, 1)
			visAudioCursor += amountToCopy
			if visAudioCursor >= visAudioSize { visAudioCursor -= visAudioSize }
			amount -= amountToCopy
			samplesRead += amountToCopy
			visSamplesPosted += UInt64(amountToCopy)
		}
	}

	@objc public func postLatency(_ latency: Double) {
		if latency >= 45.0 || latency < 0.0 {
			ignoreLatency = true
			self.latency = latency
		} else {
			self.latency = latency
			ignoreLatency = false
		}
	}

	@objc public func postFullLatency(_ latency: Double) {
		fullLatency = latency
	}

	@objc public func getFullLatency() -> Double {
		if !ignoreLatency { return fullLatency } else { return 0.0 }
	}

	@objc public func readSampleRate() -> Double {
		lock.lock()
		let rate = sampleRate != 0 ? sampleRate : 44100.0
		lock.unlock()
		return rate
	}

	@objc public func samplesPosted() -> UInt64 {
		return visSamplesPosted
	}

	private func generateSineWave(_ outPCM: UnsafeMutablePointer<Float>?, visFFT outFFT: UnsafeMutablePointer<Float>?) {
		let sinePhase = self.sinePhase
		if outPCM != nil || outFFT != nil {
			let stepSize = Double.pi * 2.0 * 5.0 / 4096.0
			var sineStep = sinePhase
			for i in 0..<2048 {
				let sinePoint = sin(sineStep)
				if let outPCM {
					outPCM[i * 2] = Float(sinePoint)
					outPCM[i * 2 + 1] = Float(sin(sineStep + stepSize))
				}
				if let outFFT {
					outFFT[i] = Float(sinePoint * 40.0 - 40.0)
				}
				sineStep = fmod(sineStep + stepSize * 2, Double.pi * 2.0)
			}
		}
	}

	@objc public func copyVisPCM(_ outPCM: UnsafeMutablePointer<Float>?, visFFT outFFT: UnsafeMutablePointer<Float>?, visFFTState st: UnsafeMutablePointer<UnsafeMutableRawPointer?>?, latencyOffset latency: Double) {
		if outPCM == nil && outFFT == nil && st == nil { return }

		if ignoreLatency || visAudio == nil || visAudioSize == 0 {
			generateSineWave(outPCM, visFFT: outFFT)
			return
		}

		if outFFT != nil && (outPCM == nil || st == nil) {
			generateSineWave(outPCM, visFFT: outFFT)
			return
		}

		var samplesRead = 0
		lock.lock()
		if sampleRate == 0 {
			lock.unlock()
			generateSineWave(outPCM, visFFT: outFFT)
			return
		}
		var latencySamples = Int(sampleRate * (self.latency + latency)) + 2048
		if latencySamples < 4096 { latencySamples = 4096 }
		var readCursor = visAudioCursor - latencySamples
		var samples = 4096
		if latencySamples + samples > visAudioSize {
			samples = visAudioSize - latencySamples
		}
		while readCursor < 0 { readCursor += visAudioSize }
		while readCursor >= visAudioSize { readCursor -= visAudioSize }
		while samples > 0 {
			var samplesToRead = visAudioSize - readCursor
			if samplesToRead > samples { samplesToRead = samples }
			cblas_scopy(Int32(samplesToRead), visAudio! + readCursor, 1, outPCM! + samplesRead, 1)
			samplesRead += samplesToRead
			readCursor += samplesToRead
			samples -= samplesToRead
			if readCursor >= visAudioSize { readCursor -= visAudioSize }
		}
		lock.unlock()

		if samplesRead < 4096 {
			memset(outPCM! + samplesRead, 0, MemoryLayout<Float>.size * (4096 - samplesRead))
		}

		if let outFFT {
			fft_calculate(st, outPCM, outFFT, 2048)
		}
	}

	@objc public func copyHeardPCM(_ outPCM: UnsafeMutablePointer<Float>, count: Int32, latencyOffset latency: Double) -> Int32 {
		var count = Int(count)
		if count <= 0 { return 0 }

		var samplesRead = 0
		lock.lock()
		defer { lock.unlock() }
		if ignoreLatency || visAudio == nil || visAudioSize == 0 || sampleRate == 0 { return 0 }
		// The newest sample heard is this far behind the newest posted.
		var latencySamples = Int(sampleRate * (self.latency + latency))
		if latencySamples < 0 { latencySamples = 0 }
		if latencySamples > visAudioSize { latencySamples = visAudioSize }
		var samples = count
		if latencySamples + samples > visAudioSize {
			samples = visAudioSize - latencySamples
		}
		var readCursor = visAudioCursor - latencySamples - samples
		while readCursor < 0 { readCursor += visAudioSize }
		while samples > 0 {
			var samplesToRead = visAudioSize - readCursor
			if samplesToRead > samples { samplesToRead = samples }
			cblas_scopy(Int32(samplesToRead), visAudio! + readCursor, 1, outPCM + samplesRead, 1)
			samplesRead += samplesToRead
			readCursor += samplesToRead
			samples -= samplesToRead
			if readCursor >= visAudioSize { readCursor -= visAudioSize }
		}
		return Int32(samplesRead)
	}

	@objc public func freeFFTState(_ state: UnsafeMutablePointer<UnsafeMutableRawPointer?>?) {
		fft_free(state)
	}
}
