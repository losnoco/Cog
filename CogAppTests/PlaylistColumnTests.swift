import AppKit
import XCTest

final class PlaylistColumnTests: XCTestCase {
	@MainActor
	func testToolbarClearanceFollowsDockAndTabVisibility() {
		// A detached view tree models the full-size content and its layout guide.
		let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
		let guide = NSLayoutGuide()
		root.addLayoutGuide(guide)
		let toolbar = guide.topAnchor.constraint(equalTo: root.topAnchor, constant: 60)
		let tabs = NSView()
		let playlist = NSView()
		let stack = NSStackView(views: [tabs, playlist])
		stack.orientation = .vertical
		stack.spacing = 0
		stack.detachesHiddenViews = true
		let column = PlaylistColumn(stack: stack)
		column.translatesAutoresizingMaskIntoConstraints = false
		root.addSubview(column)
		let dock = column.topAnchor.constraint(equalTo: root.topAnchor)
		NSLayoutConstraint.activate([
			toolbar, guide.bottomAnchor.constraint(equalTo: root.bottomAnchor),
			guide.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			guide.trailingAnchor.constraint(equalTo: root.trailingAnchor),
			dock, column.bottomAnchor.constraint(equalTo: root.bottomAnchor),
			column.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			column.trailingAnchor.constraint(equalTo: root.trailingAnchor),
			tabs.heightAnchor.constraint(equalToConstant: 30)
		])
		column.setContentLayoutGuide(guide)
		for (inset, pane) in [(60, 0), (60, 170), (60, 20), (38, 0), (0, 0), (60, 0)] {
			toolbar.constant = CGFloat(inset)
			dock.constant = CGFloat(pane)
			for hidden in [true, false, true] {
				tabs.isHidden = hidden
				root.layoutSubtreeIfNeeded()
				let top = root.bounds.maxY - root.convert(playlist.bounds, from: playlist).maxY
				XCTAssertEqual(top, CGFloat(max(inset, pane) + (hidden ? 0 : 30)), accuracy: 0.5,
				               "toolbar \(inset), dock \(pane), hidden \(hidden)")
			}
		}
	}
}
