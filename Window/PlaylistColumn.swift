import AppKit

/// Keeps the playlist below both the window toolbar and any panes docked above it.
final class PlaylistColumn: NSView {
	private let stack: NSStackView
	private var toolbarClearance: NSLayoutConstraint?

	init(stack: NSStackView) {
		self.stack = stack
		super.init(frame: stack.frame)
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)
		// Prefer filling the column, but yield to the toolbar while it overlaps.
		let fill = stack.topAnchor.constraint(equalTo: topAnchor)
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

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		// Docking can detach the column and remove constraints to its ancestors.
		setContentLayoutGuide(window?.contentLayoutGuide)
	}

	func setContentLayoutGuide(_ guide: Any?) {
		toolbarClearance?.isActive = false
		toolbarClearance = nil
		guard let guide else { return }
		let clearance = NSLayoutConstraint(item: stack, attribute: .top, relatedBy: .greaterThanOrEqual,
		                                   toItem: guide, attribute: .top, multiplier: 1, constant: 0)
		// Allow a transient zero-height split during docking.
		clearance.priority = .init(999)
		clearance.isActive = true
		toolbarClearance = clearance
	}
}
