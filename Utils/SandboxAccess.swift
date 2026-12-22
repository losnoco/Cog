import Foundation

/// One security scope per cached bookmark, shared by nested callers on the main queue.
final class SandboxAccess {
	private var users = 0
	private var stop: (() -> Void)?

	func begin(start: () -> Bool, stop: @escaping () -> Void) {
		if self.stop == nil, start() { self.stop = stop }
		users += 1
	}

	/// Returns true when the broker can drop the cached entry.
	func end() -> Bool {
		if users > 0 { users -= 1 }
		if users == 0 { shutdown() }
		return users == 0
	}

	func shutdown() {
		let release = stop
		stop = nil
		release?()
	}
}
