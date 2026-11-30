//
//  ContentTypes.swift
//  Cog
//
//  Created by Christopher Snowhill on 9/30/26.
//

import Foundation
import UniformTypeIdentifiers

/// Open and save panels filter by UTType now, not by filename extension.
@objc(CogContentTypes)
final class ContentTypes: NSObject {
	/// Every type registered for each extension. An extension can be
	/// claimed by several apps under different types, and a file may be
	/// typed as any of them, so taking only the preferred one could grey out
	/// files the extension list accepts. An extension nothing has declared
	/// gets a dynamic type, so no extension goes unmatched.
	@objc(typesForExtensions:)
	static func types(forExtensions extensions: [String]) -> [UTType] {
		var seen = Set<UTType>()
		return extensions.flatMap { ext -> [UTType] in
			// Both flavors of dynamic type for an extension nothing declares: the
			// tag query answers with a type keyed to the extension alone, while a
			// file with that extension gets a dynamic type of its own, and those
			// two identifiers never conform to each other. The preferred type for
			// the extension is the one files match, so take it along with the tags.
			var found = UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: nil)
			if let preferred = UTType(filenameExtension: ext) {
				found.append(preferred)
			}
			return found
		}
			.filter { seen.insert($0).inserted }
	}
}
