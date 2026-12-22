//
//  AudioScrobblerTrack.swift
//  Cog
//
//  Created by Leonardo Lobato on 08/08/25.
//

import Foundation

@objc
public class AudioScrobblerTrack: NSObject {
    public let title: String
    public let artist: String?
    public let albumArtist: String?
    public let album: String?
    public let trackNumber: Int
    public let length: TimeInterval
    /// MusicBrainz identifiers from the file's tags, for ListenBrainz.
    @objc public var recordingMBID: String?
    @objc public var releaseMBID: String?
    @objc public var artistMBIDs: [String] = []

    @objc
    public init(title: String, artist: String?, albumArtist: String?, album: String?, trackNumber: Int, length: TimeInterval) {
        self.title = title
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.trackNumber = trackNumber
        self.length = length
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let rhs = object as? AudioScrobblerTrack else { return false }
        let lhs = self
        guard lhs.title == rhs.title else { return false }
        guard lhs.artist == rhs.artist else { return false }
        guard lhs.albumArtist == rhs.albumArtist else { return false }
        guard lhs.album == rhs.album else { return false }
        guard lhs.trackNumber == rhs.trackNumber else { return false }
        guard lhs.length == rhs.length else { return false }
        return true
    }

}
