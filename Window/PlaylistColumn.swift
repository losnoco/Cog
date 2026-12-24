import AppKit

/// Keeps the playlist below the window toolbar and any panes docked above it.
///
/// The split view extends under the toolbar so the sidebar can show its
/// full-height glass. The column therefore clears the toolbar through its own
/// safe area — which AppKit insets by the toolbar and reduces where a docked
/// pane above covers it — not through a constraint to the window's content
/// layout guide. That guide sits outside the split view, and a strong
/// constraint to it drags the whole split view down below the toolbar,
/// defeating the full-height sidebar and drawing its glass over the playlist.
final class PlaylistColumn: NSView {
	private let stack: NSStackView

	init(stack: NSStackView) {
		self.stack = stack
		super.init(frame: stack.frame)
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)
		// Fill from the safe-area top, below the toolbar. Yield during the
		// transient zero-height split while docking rearranges the column.
		let fill = stack.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor)
		fill.priority = .init(998)
		NSLayoutConstraint.activate([
			fill,
			stack.leadingAnchor.constraint(equalTo: leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor),
			stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor)
		])
	}

	required init?(coder: NSCoder) {
		fatalError("PlaylistColumn is made in code")
	}
}
