//
//  WaveformSliderCell.swift
//  Cog
//
//  The position slider's cell: while the waveform seek bar is on, it draws
//  the playing track's waveform as the bar, the played part in the accent
//  colour, with a slim playhead for the knob; a flat line while there is
//  none (stopped, or not scanned yet). With Music Analysis on, the track's
//  sections shade the bar behind it, in the Track Map's colors. Otherwise
//  it draws the stock slider.
//  It keeps no state (cells get copied); the slider redraws it when the
//  waveform or a setting changes.
//

import AppKit
import CogAudio

@objc(WaveformSliderCell)
final class WaveformSliderCell: TrackingCell {
	/// Silence throughout, drawn as a hairline.
	private static let flat: Waveform = {
		var waveform = Waveform()
		waveform.scanned = [Bool](repeating: true, count: Waveform.bucketCount)
		return waveform
	}()

	private var shownWaveform: Waveform? {
		guard UserDefaults.standard.bool(forKey: WaveformController.enabledKey) else { return nil }
		return WaveformController.shared.waveform ?? Self.flat
	}

	/// Where the waveform goes: the bar's span between the knob's centres at
	/// either end, and the slider's height.
	private func waveformArea(bar: NSRect) -> NSRect {
		let bounds = controlView?.bounds ?? bar
		let inset = knobThickness / 2
		return NSRect(x: bar.minX + inset, y: bounds.minY + 2, width: max(bar.width - 2 * inset, 1), height: max(bounds.height - 4, 1))
	}

	private func playheadX(in area: NSRect) -> CGFloat {
		let span = maxValue - minValue
		let fraction = span > 0 ? min(max((doubleValue - minValue) / span, 0), 1) : 0
		return area.minX + CGFloat(fraction) * area.width
	}

	override func drawBar(inside rect: NSRect, flipped: Bool) {
		guard let waveform = shownWaveform, let context = NSGraphicsContext.current?.cgContext else {
			return super.drawBar(inside: rect, flipped: flipped)
		}
		let defaults = UserDefaults.standard
		let area = waveformArea(bar: rect)
		let (peak, rms) = waveform.paths(in: area, columns: Int(area.width), logScale: defaults.bool(forKey: WaveformController.logScaleKey),
		                                 rectified: defaults.bool(forKey: WaveformController.rectifiedKey), flipped: flipped)
		drawSections(in: area, context: context)
		let playhead = playheadX(in: area)
		let accent = isEnabled ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
		let parts: [(clip: NSRect, peak: NSColor, rms: NSColor)] = [
			(NSRect(x: area.minX, y: area.minY, width: playhead - area.minX, height: area.height), accent.withAlphaComponent(0.5), accent),
			(NSRect(x: playhead, y: area.minY, width: area.maxX - playhead, height: area.height), .tertiaryLabelColor, .secondaryLabelColor),
		]
		for part in parts where part.clip.width > 0 {
			context.saveGState()
			context.clip(to: part.clip)
			context.addPath(peak)
			context.setFillColor(part.peak.cgColor)
			context.fillPath()
			context.addPath(rms)
			context.setFillColor(part.rms.cgColor)
			context.fillPath()
			context.restoreGState()
		}
	}

	/// A soft band per section, with a hairline between them so that two
	/// of like color still read as two.
	private func drawSections(in area: NSRect, context: CGContext) {
		let sections = WaveformController.shared.sections
		let span = maxValue - minValue
		guard !sections.isEmpty, span > 0 else { return }
		let alpha: CGFloat = isEnabled ? 0.2 : 0.1
		for (index, section) in sections.enumerated() {
			let from = area.minX + CGFloat(max(0, min(1, (section.start - minValue) / span))) * area.width
			let to = area.minX + CGFloat(max(0, min(1, (section.end - minValue) / span))) * area.width
			guard to - from > 1 else { continue }
			let rgb = TrackMap.sectionRGB[index % TrackMap.sectionRGB.count]
			context.setFillColor(NSColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: alpha).cgColor)
			context.fill(NSRect(x: from + 0.5, y: area.minY, width: to - from - 1, height: area.height))
		}
	}

	override func drawKnob(_ knobRect: NSRect) {
		guard shownWaveform != nil else { return super.drawKnob(knobRect) }
		let area = waveformArea(bar: barRect(flipped: controlView?.isFlipped ?? false))
		let x = playheadX(in: area)
		NSColor.labelColor.setFill()
		NSRect(x: x - 1, y: area.minY, width: 2, height: area.height).fill()
	}
}
