//
//  ContainerNode.swift
//  Cog
//
//  Created by Vincent Spader on 10/15/07.
//  Copyright 2007 Vincent Spader. All rights reserved.
//

import CogAudio
import Foundation

@objc(ContainerNode)
class ContainerNode: PathNode {
	// Formats that may carry an embedded cue sheet, such as FLAC, are
	// containers by extension, but most such files hold one track. Until the
	// node is expanded it offers to expand; once that finds no tracks, it is
	// a plain file.
	override func isLeaf() -> Bool {
		hasLoadedSubpaths && (subpaths?.isEmpty ?? true)
	}

	override func updatePath() {
		guard let url = URL else { return }
		let urls = (AudioContainer.urls(forContainerURL: url) as? [URL]) ?? []

		var paths: [ContainedNode] = []
		for u in urls {
			paths.append(ContainedNode(dataSource: dataSource, url: u))
		}

		setSubpaths(paths)
	}
}
