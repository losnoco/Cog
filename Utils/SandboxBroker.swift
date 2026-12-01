//
//  SandboxBroker.swift
//  Cog
//
//  Created by Christopher Snowhill on 6/20/22.
//  Copyright 2022 Christopher Snowhill. All rights reserved.
//

import AppKit
import CogAudio
import CogPlaylist
import CoreData
import Foundation

private class SandboxEntry {
	let token: SandboxToken
	var refCount = 1
	var secureUrl: URL?
	let path: String?
	let isFolder: Bool

	init(token: SandboxToken) {
		self.token = token
		self.path = token.path
		self.isFolder = token.folder
	}
}

// The main queue is the only queue the broker dispatches to; running directly
// when already on the main thread avoids the deadlock a nested sync would cause.
private func performOnMainSync(_ block: @escaping () -> Void) {
	if Thread.isMainThread {
		block()
	} else {
		DispatchQueue.main.sync(execute: block)
	}
}

private func performOnMainAsync(_ block: @escaping () -> Void) {
	if Thread.isMainThread {
		block()
	} else {
		DispatchQueue.main.async(execute: block)
	}
}

// The CogSandboxBroker conformance is declared in Objective-C (the
// PlaylistLoader.m category), as the original .m class extension did: the
// protocol's +sharedSandboxBroker imports as an optional existential return,
// which Swift callers of the concrete type cannot witness directly.
@objc(SandboxBroker)
final class SandboxBroker: NSObject {
	nonisolated(unsafe) private static let sharedInstance = SandboxBroker()
	private var storage: [SandboxEntry] = []
	nonisolated(unsafe) private static var warnedYet = false

	@objc(sharedSandboxBroker)
	class func shared() -> SandboxBroker {
		return sharedInstance
	}

	private class func sharedPersistentContainer() -> NSPersistentContainer {
		return PlaylistController.sharedPersistentContainer()
	}

	@objc(urlWithoutFragment:)
	class func urlWithoutFragment(_ url: URL) -> URL? {
		if !url.isFileURL { return url }

		let url = CogNormalizeURL(url) ?? url

		let s = url.path
		if s.isEmpty { return nil } // Cool, the resource no longer exists!

		if let r = (s as NSString).range(of: "#", options: .backwards).location as Int?, r != NSNotFound {
			// Chop the fragment.
			let newURLString = (s as NSString).substring(to: r)
			return URL(fileURLWithPath: newURLString)
		} else {
			return url
		}
	}

	override init() {
		super.init()
	}

	@objc func shutdown() {
		for obj in storage {
			obj.secureUrl?.stopAccessingSecurityScopedResource()
		}
	}

	@objc(isPath:aSubdirectoryOf:)
	class func isPath(_ path: URL, aSubdirectoryOf directory: URL) -> Bool {
		let pathComponents = path.pathComponents
		let directoryComponents = directory.pathComponents

		if pathComponents.count < directoryComponents.count {
			return false
		}

		for i in 0..<directoryComponents.count {
			if pathComponents[i] != directoryComponents[i] {
				return false
			}
		}

		return true
	}

	private func recursivePathTest(_ url: URL) -> SandboxEntry? {
		var ret: SandboxEntry?

		let pc = SandboxBroker.sharedPersistentContainer()

		let folderPredicate = NSPredicate(format: "folder == NO")
		let filePredicate = NSPredicate(format: "path == %@", url.path)

		pc.viewContext.performAndWait {
			let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [folderPredicate, filePredicate])

			let request = NSFetchRequest<NSManagedObject>(entityName: "SandboxToken")
			request.predicate = predicate

			if let results = try? pc.viewContext.fetch(request), let first = results.first as? SandboxToken {
				ret = SandboxEntry(token: first)
			}

			if ret == nil {
				let pred = NSPredicate(format: "folder == YES")
				let sortDescriptor = NSSortDescriptor(key: "path.length", ascending: false)

				let req = NSFetchRequest<NSManagedObject>(entityName: "SandboxToken")
				req.sortDescriptors = [sortDescriptor]
				req.predicate = pred

				if let results = try? pc.viewContext.fetch(req) {
					for case let token as SandboxToken in results {
						if let tp = token.path, SandboxBroker.isPath(url, aSubdirectoryOf: URL(fileURLWithPath: tp)) {
							ret = SandboxEntry(token: token)
							break
						}
					}
				}
			}
		}

		guard let entry = ret else { return nil }

		if let values = try? URL.resourceValues(forKeys: [.volumeURLKey], fromBookmarkData: entry.token.bookmark ?? Data()),
		   let volumeUrl = values.volume, volumeUrl.isFileURL {
			if !FileManager.default.fileExists(atPath: volumeUrl.path) {
				return nil
			}
		}

		var isStale = false
		guard let secureUrl = try? URL(resolvingBookmarkData: entry.token.bookmark ?? Data(), options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale) else {
			NSLog("Failed to access bookmark for URL: %@", entry.token.path ?? "")
			return nil
		}

		pc.viewContext.performAndWait {
			entry.secureUrl = secureUrl
		}

		return entry
	}

	@objc func addFolderIfMissing(_ folderUrl: URL) {
		if !folderUrl.isFileURL { return }

		let folderUrl = CogNormalizeURL(folderUrl) ?? folderUrl

		performOnMainAsync {
			var entry: SandboxEntry?

			for e in self.storage {
				if let p = e.path, e.isFolder, SandboxBroker.isPath(folderUrl, aSubdirectoryOf: URL(fileURLWithPath: p)) {
					entry = e
					break
				}
			}

			if entry == nil {
				entry = self.recursivePathTest(folderUrl)
			}

			if entry == nil {
				guard let bookmark = try? folderUrl.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else {
					NSLog("Failed to add bookmark for URL: %@", folderUrl.absoluteString)
					return
				}

				let pc = SandboxBroker.sharedPersistentContainer()

				pc.viewContext.performAndWait {
					let token = NSEntityDescription.insertNewObject(forEntityName: "SandboxToken", into: pc.viewContext) as! SandboxToken
					token.path = folderUrl.path
					token.bookmark = bookmark
					SandboxBroker.cleanupFolderAccess()
				}
			}
		}
	}

	@objc func addFileIfMissing(_ fileUrl: URL) {
		if !fileUrl.isFileURL { return }

		let fileUrl = CogNormalizeURL(fileUrl) ?? fileUrl

		guard let url = SandboxBroker.urlWithoutFragment(fileUrl) else { return }

		performOnMainAsync {
			var entry: SandboxEntry?

			for e in self.storage {
				if let p = e.path {
					if (e.isFolder && SandboxBroker.isPath(url, aSubdirectoryOf: URL(fileURLWithPath: p))) ||
						(!e.isFolder && url == URL(fileURLWithPath: p)) {
						entry = e
						break
					}
				}
			}

			if entry == nil {
				entry = self.recursivePathTest(url)
			}

			if entry == nil {
				guard let bookmark = try? fileUrl.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else {
					NSLog("Failed to add bookmark for URL: %@", url.absoluteString)
					return
				}

				let pc = SandboxBroker.sharedPersistentContainer()

				pc.viewContext.performAndWait {
					let token = NSEntityDescription.insertNewObject(forEntityName: "SandboxToken", into: pc.viewContext) as! SandboxToken
					token.path = url.path
					token.bookmark = bookmark
					token.folder = false
				}
			}
		}
	}

	@objc func requestFolderForFile(_ fileUrl: URL) {
		if !fileUrl.isFileURL { return }
		let folderUrl = (CogNormalizeURL(fileUrl) ?? fileUrl).deletingLastPathComponent()

		performOnMainSync {
			var entry: SandboxEntry?

			for e in self.storage {
				if let p = e.path, e.isFolder, SandboxBroker.isPath(folderUrl, aSubdirectoryOf: URL(fileURLWithPath: p)) {
					entry = e
					break
				}
			}

			if entry == nil {
				entry = self.recursivePathTest(folderUrl)
			}

			if entry == nil {
				if !SandboxBroker.warnedYet {
					let alert = NSAlert()
					alert.messageText = NSLocalizedString("GrantPathTitle", comment: "Title of file dialog for granting folder access")
					alert.informativeText = NSLocalizedString("GrantPathMessage", comment: "Message to new users regarding file permissions")
					alert.addButton(withTitle: NSLocalizedString("GrantPathOK", comment: "OK button text"))
					alert.addButton(withTitle: NSLocalizedString("GrantPathStopWarning", comment: "Button to stop warnings for session"))

					if alert.runModal() == .alertSecondButtonReturn {
						SandboxBroker.warnedYet = true
					}
				}

				let panel = NSOpenPanel()
				panel.allowsMultipleSelection = false
				panel.canChooseDirectories = true
				panel.canChooseFiles = false
				panel.isFloatingPanel = true
				panel.directoryURL = folderUrl
				panel.title = NSLocalizedString("GrantPathTitle", comment: "Title of file dialog for granting folder access")
				let result = panel.runModal()
				if result == .OK {
					guard let folderUrl = panel.url else { return }
					guard let bookmark = try? folderUrl.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else {
						NSLog("Failed to add bookmark for URL: %@", folderUrl.absoluteString)
						return
					}

					let pc = SandboxBroker.sharedPersistentContainer()

					let token = NSEntityDescription.insertNewObject(forEntityName: "SandboxToken", into: pc.viewContext) as! SandboxToken
					token.path = folderUrl.path
					token.bookmark = bookmark
					SandboxBroker.cleanupFolderAccess()
				}
			}
		}
	}

	@objc(cleanupFolderAccess)
	class func cleanupFolderAccess() {
		let pc = SandboxBroker.sharedPersistentContainer()

		let sortDescriptor = NSSortDescriptor(key: "path.length", ascending: true)
		let request = NSFetchRequest<NSManagedObject>(entityName: "SandboxToken")
		request.sortDescriptors = [sortDescriptor]

		pc.viewContext.perform {
			guard let results = try? pc.viewContext.fetch(request) else { return }
			var resultsCopy = results

			var isUpdated = false

			if resultsCopy.count > 0 {
				var i = 0
				while i < resultsCopy.count - 1 {
					let token = resultsCopy[i] as! SandboxToken
					let url = URL(fileURLWithPath: token.path ?? "")
					var j = i + 1
					while j < resultsCopy.count {
						let compareToken = resultsCopy[j] as! SandboxToken
						if SandboxBroker.isPath(URL(fileURLWithPath: compareToken.path ?? ""), aSubdirectoryOf: url) {
							pc.viewContext.delete(compareToken)
							isUpdated = true
							resultsCopy.remove(at: j)
						} else {
							j += 1
						}
					}
					i += 1
				}
			}

			if isUpdated {
				do {
					try pc.viewContext.save()
				} catch {
					NSLog("Error saving data: %@", error.localizedDescription)
				}
			}
		}
	}

	@objc func beginFolderAccess(_ fileUrl: URL) -> UnsafeRawPointer? {
		guard let folderUrl = SandboxBroker.urlWithoutFragment(fileUrl), folderUrl.isFileURL else {
			return nil
		}

		var entry: SandboxEntry?

		let sandboxPath = folderUrl.path

		performOnMainSync {
			for e in self.storage {
				if let p = e.path {
					if (e.isFolder && SandboxBroker.isPath(folderUrl, aSubdirectoryOf: URL(fileURLWithPath: p))) ||
						(!e.isFolder && p == sandboxPath) {
						e.refCount += 1
						entry = e
						break
					}
				}
			}

			if entry == nil {
				entry = self.recursivePathTest(folderUrl)
				if let entry {
					self.storage.append(entry)
				}
			}

			entry?.secureUrl?.startAccessingSecurityScopedResource()
		}

		if let entry {
			return UnsafeRawPointer(Unmanaged.passRetained(entry).toOpaque())
		} else {
			return nil
		}
	}

	@objc func endFolderAccess(_ handle: UnsafeRawPointer?) {
		guard let handle else { return }
		let entry = Unmanaged<SandboxEntry>.fromOpaque(handle).takeRetainedValue()

		performOnMainAsync {
			if entry.refCount > 1 {
				entry.refCount -= 1
			} else {
				if let secureUrl = entry.secureUrl {
					secureUrl.stopAccessingSecurityScopedResource()
					entry.secureUrl = nil
				}
				entry.refCount = 0

				self.storage.removeAll { $0 === entry }
			}
		}
	}

	@objc func bookmarkDataForHandle(_ handle: UnsafeRawPointer?) -> Data? {
		guard let handle else { return nil }
		let entry = Unmanaged<SandboxEntry>.fromOpaque(handle).takeUnretainedValue()
		return entry.token.bookmark
	}

	@objc func areAllPathsSafe(_ urls: [Any]) -> Bool {
		for case let url as URL in urls {
			if !url.isFileURL { continue }
			if recursivePathTest(CogNormalizeURL(url) ?? url) == nil {
				return false
			}
		}
		return true
	}
}
