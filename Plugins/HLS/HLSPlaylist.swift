//
//  HLSPlaylist.swift
//  HLS
//
//  Created by Claude on 2026-05-05.
//  Rewritten by Christopher Snowhill on 2026-05-06
//  Copyright 2026 __LoSnoCo__. All rights reserved.
//

import Foundation

enum HLSPlaylistType: Int {
	case unspecified = 0
	case event = 1
	case vod = 2
}

class HLSPlaylist {
	// The original URL we fetched the playlist from. After redirects this may
	// differ from the URL we started with -- relative segment URIs should be
	// resolved against this.
	var url: URL?

	var isMasterPlaylist = false
	var isLiveStream = true        // true until ENDLIST or PLAYLIST-TYPE:VOD seen
	var hasEndList = false
	var version = 1
	var targetDuration = 10
	var mediaSequence = 0
	var discontinuitySequence = 0
	var type: HLSPlaylistType = .unspecified

	var segments: [HLSSegment] = []
	var variants: [HLSVariant] = []
}
