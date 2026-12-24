import AppKit
import XCTest

final class PlaylistColumnTests: XCTestCase {
	/// The column fills its stack from the safe-area top, so the playlist stays
	/// below the toolbar without a constraint to the window's content layout
	/// guide (which would drag the full-height split view down below the
	/// toolbar). Model the toolbar with an additional safe-area inset.
	@MainActor
	func testPlaylistClearsToolbarSafeAreaAndTabVisibility() {
		let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
		let tabs = NSView()
		let playlist = NSView()
		let stack = NSStackView(views: [tabs, playlist])
		stack.orientation = .vertical
		stack.spacing = 0
		stack.detachesHiddenViews = true
		let column = PlaylistColumn(stack: stack)
		column.translatesAutoresizingMaskIntoConstraints = false
		root.addSubview(column)
		NSLayoutConstraint.activate([
			column.topAnchor.constraint(equalTo: root.topAnchor),
			column.bottomAnchor.constraint(equalTo: root.bottomAnchor),
			column.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			column.trailingAnchor.constraint(equalTo: root.trailingAnchor),
			tabs.heightAnchor.constraint(equalToConstant: 30)
		])
		for inset in [CGFloat(0), 52, 66, 38] {
			column.additionalSafeAreaInsets = NSEdgeInsets(top: inset, left: 0, bottom: 0, right: 0)
			for hidden in [true, false, true] {
				tabs.isHidden = hidden
				root.layoutSubtreeIfNeeded()
				let top = root.bounds.maxY - root.convert(playlist.bounds, from: playlist).maxY
				XCTAssertEqual(top, inset + (hidden ? 0 : 30), accuracy: 0.5,
				               "toolbar \(inset), hidden \(hidden)")
			}
		}
	}
}
