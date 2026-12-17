//
//  FolderPicker.swift
//  Cog (iOS)
//
//  The folder grant the macOS app asks for with an open panel when a
//  playlist or cue sheet plays files the picker's grant does not cover.
//  SwiftUI's file importer does not present on a Mac, so the document
//  picker is presented directly, at the folder; the add waits for its
//  result, which must arrive even if the picker goes away without one.
//

import UIKit
import UniformTypeIdentifiers

/// Presents the document picker for a folder and reports what was picked,
/// or nil, exactly once. The delegate reports a pick or a cancel, and the
/// picker's disappearance reports anything else, so the add waiting never
/// waits forever.
@MainActor
final class FolderPicker: NSObject, UIDocumentPickerDelegate {
	private let completion: @MainActor (URL?) -> Void
	private let controller: GrantPickerController
	private var finished = false

	init(folder: URL, completion: @escaping @MainActor (URL?) -> Void) {
		self.completion = completion
		controller = GrantPickerController(forOpeningContentTypes: [.folder])
		super.init()
		controller.directoryURL = folder
		controller.delegate = self
		controller.onGone = { [weak self] in self?.finish(nil) }
	}

	/// Presents over whatever is shown, as the macOS panel floats over the
	/// app. With nothing to present on, the add goes on without the grant.
	func present() {
		guard let top = Self.topViewController() else {
			finish(nil)
			return
		}
		top.present(controller, animated: true)
	}

	/// Answers the add waiting with no grant, if the picker has not already
	/// answered it: a window closed while it was up.
	func cancel() {
		finish(nil)
	}

	private func finish(_ url: URL?) {
		guard !finished else { return }
		finished = true
		completion(url)
	}

	private static func topViewController() -> UIViewController? {
		let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
		let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
		let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
		var top = window?.rootViewController
		while let presented = top?.presentedViewController {
			top = presented
		}
		return top
	}

	@objc nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
		let picked = urls.first
		Task { @MainActor in self.finish(picked) }
	}

	@objc nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
		Task { @MainActor in self.finish(nil) }
	}
}

/// The document picker, reporting its disappearance so a teardown nothing
/// else reports still answers the add waiting for it.
private final class GrantPickerController: UIDocumentPickerViewController {
	var onGone: (@MainActor () -> Void)?

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		onGone?()
	}
}
