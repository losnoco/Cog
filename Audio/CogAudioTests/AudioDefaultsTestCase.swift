import XCTest

/// Some DSP stages read the process defaults directly. Restore just the keys
/// under test, including on assertion failure, after the stage has torn down.
class AudioDefaultsTestCase: XCTestCase {
	var settingsUnderTest: [String] { [] }

	override func invokeTest() {
		let defaults = UserDefaults.standard
		let previous = settingsUnderTest.map { ($0, defaults.object(forKey: $0)) }
		defer {
			for (key, value) in previous { defaults.set(value, forKey: key) }
		}
		super.invokeTest()
	}
}
