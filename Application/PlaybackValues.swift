import Foundation

enum PlaybackValues {
	// KVC boxes the scalar result of doubleValue.
	static func seekTime(from sender: Any?) -> Double? {
		guard let sender = sender as? NSObject, sender.responds(to: Selector(("doubleValue"))) else { return nil }
		return (sender.value(forKey: "doubleValue") as? NSNumber)?.doubleValue ?? 0
	}

	static func scrobbleThreshold(duration: Double) -> Double {
		duration >= 30 ? min(240, duration / 2) : 0
	}
}
