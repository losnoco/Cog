/// A new request supersedes any metadata read still in flight, even for the same URL.
struct PreviewRequest {
	private var generation = 0

	mutating func begin() -> Int {
		generation += 1
		return generation
	}

	mutating func cancel() { generation += 1 }

	func accepts(_ request: Int) -> Bool {
		generation == request && !Task.isCancelled
	}
}
