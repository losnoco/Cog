//
//  AudioScrobbler.swift
//  Cog
//
//  Created by Leonardo Lobato on 08/08/25.
//

import Foundation

public class AudioScrobbler: NSObject, @unchecked Sendable {

    let lastFM: LastFMAPI

    @objc
    public static let shared: AudioScrobbler = AudioScrobbler()

    /// Whether this build offers Last.fm at all. While it is false, nothing is
    /// sent to Last.fm and neither app shows its settings.
    @objc
    public static let isAvailable = false

    public var enabled: Bool {
        get {
            guard Self.isAvailable else {
                return false
            }
            guard Secrets.lastFmApiSecret.count > 0 && Secrets.lastFmApiKey.count > 0 else {
                return false
            }
            guard lastFM.isAuthenticated else {
                return false
            }
            return UserDefaults.standard.bool(forKey: "enableAudioScrobbler")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "enableAudioScrobbler")
        }
    }

    override init() {
        lastFM = LastFMAPI(
            apiKey: Secrets.lastFmApiKey,
            apiSecret: Secrets.lastFmApiSecret
        )
    }

    private func setNowPlaying(_ track: AudioScrobblerTrack) {
        guard enabled else {
            return
        }
        var params: [String: String] = [
            "track": track.title
        ]

        let artist: String? = track.artist
        if let artist {
            params["artist"] = artist
        }
        if let albumArtist = track.albumArtist, albumArtist != artist {
            params["albumArtist"] = albumArtist
        }
        if let album = track.album {
            params["album"] = album
        }
        if track.trackNumber > 0 {
            params["trackNumber"] = "\(track.trackNumber)"
        }
        if track.length > 0 {
            params["duration"] = "\(Int(track.length))"
        }
        guard params.count > 0 else {
            return
        }
        lastFM.request("track.updateNowPlaying", params: params)
    }

    // MARK: - Scrobbling

    struct NowPlaying: Equatable {
        let track: AudioScrobblerTrack
        let start: Date
        static func == (lhs: NowPlaying, rhs: NowPlaying) -> Bool {
            guard lhs.track.isEqual(rhs.track) else { return false }
            guard lhs.start == rhs.start else { return false }
            return true
        }
    }

    var nowPlaying: NowPlaying?
    var lastScrobble: NowPlaying?

    @objc
    public func updateNowPlaying(_ track: AudioScrobblerTrack) {
        guard enabled else { return }
        guard nowPlaying?.track != track else { return }
        lastScrobble = nil
        nowPlaying = NowPlaying(track: track, start: Date())
        setNowPlaying(track)
    }

    @objc
    public func scrobbleTrack(_ track: AudioScrobblerTrack) {
        guard enabled else { return }
        guard let nowPlaying, nowPlaying.track.isEqual(track) else { return }
        guard lastScrobble != nowPlaying else { return }

        print("AudioScrobbler: will scrobble [\(nowPlaying.track.title)]")
        lastScrobble = nowPlaying

        var params: [String: String] = [
            "track": track.title,
            "timestamp": "\(Int(nowPlaying.start.timeIntervalSince1970))"
        ]

        let artist: String? = track.artist
        if let artist {
            params["artist"] = artist
        }
        if let albumArtist = track.albumArtist, albumArtist != artist {
            params["albumArtist"] = albumArtist
        }
        if let album = track.album {
            params["album"] = album
        }
        if track.trackNumber > 0 {
            params["trackNumber"] = "\(track.trackNumber)"
        }
        if track.length > 0 {
            params["duration"] = "\(Int(track.length))"
        }

        // TODO: setup a local cache queue to send scrobbles in
        // case the request fails
        lastFM.request("track.scrobble", params: params)
    }

}
