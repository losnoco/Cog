//
//  FileTags.swift
//  Cog
//
//  One file's save, as the tag editor and the ReplayGain scan hand it to
//  TagSaver: `tags` in the writer's terms (Plugin.h), the whole set when
//  `replace`, otherwise only the tags it names. Built once and only read
//  after, so it may cross to the save queue.
//

import Foundation

struct FileTags: @unchecked Sendable {
	let url: URL
	let tags: [String: Any]
	let replace: Bool
}