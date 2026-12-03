//
//  CogRemoteControlTarget.h
//  CogRemoteControl
//
//  Created by Kevin López Brante on 2026-07-01.
//
//  The boundary between the MCP server framework and the host app, kept in
//  Objective-C so the 10.15 app can compile against this 13.0-only framework
//  (Swift module imports enforce the deployment target; ObjC headers don't).
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

API_AVAILABLE(macos(13.0))
NS_SWIFT_UI_ACTOR
NS_SWIFT_SENDABLE
@protocol CogRemoteControlTarget <NSObject>

- (void)remotePlay;
- (void)remotePause;
- (void)remoteResume;
- (void)remoteStop;
- (void)remoteNext;
- (void)remotePrevious;

/// nil when stopped; otherwise keys: title, artist, album (NSString),
/// position, length (NSNumber seconds), status (@"playing"/@"paused"),
/// seekable (NSNumber bool), rating (NSNumber 0-5, 0 = none), url
/// (NSString). Values may be missing when unknown.
- (nullable NSDictionary<NSString *, id> *)remoteNowPlaying;

/// The current track's embedded or folder artwork: keys data (NSData) and
/// mimeType (NSString). nil when stopped or when the track has none.
- (nullable NSDictionary<NSString *, id> *)remoteArtwork;

/// Rates the current track, 0-5 (0 removes the rating). NO when stopped.
- (BOOL)remoteSetCurrentRating:(NSInteger)rating;

/// What the Info Inspector shows for the current track (index nil) or the
/// shown playlist's entry at index; nil when stopped or the index is
/// invalid. JSON-ready values under snake_case keys (title, artist,
/// album_artist, album, composer, genre, date, year, track, disc, comment,
/// length, url, filename, sample_rate, channels, bitrate, bits_per_sample,
/// codec, encoding, cuesheet, replaygain (with applied: a code such as
/// @"album_gain_peak" or @"none"), play_count, first_seen,
/// last_played, rating), and tags: every tag under the name its reader gave
/// it, each an array of strings. Values may be missing when unknown.
- (nullable NSDictionary<NSString *, id> *)remoteInfoForEntryAtIndex:(nullable NSNumber *)index NS_SWIFT_NAME(remoteInfo(forEntryAt:));

/// What the Signal Inspector shows, JSON-ready; nil while nothing plays.
/// Keys: verdict (@"bit_perfect", @"modified" or @"unknown"), summary and
/// description (in English, whatever the interface's language), stages
/// (array of id, name,
/// state: @"passes"/@"modifies"/@"bypassed", detail, format), and status:
/// CogAudioOutputStatusDidChangeNotification's userInfo, with each audio
/// format as a dictionary.
- (nullable NSDictionary<NSString *, id> *)remoteSignalPath;

/// Volume on the linear 0-100 scale used by the volume slider.
- (double)remoteVolume;
- (void)remoteSetVolume:(double)volume;

/// nil when stopped; otherwise seconds into the current track.
- (nullable NSNumber *)remotePosition;
- (void)remoteSeekTo:(double)position NS_SWIFT_NAME(remoteSeek(to:));
- (BOOL)remoteIsSeekable;

/// Modes: @"off", @"albums", @"all".
- (NSString *)remoteShuffleMode;
- (void)remoteSetShuffleMode:(NSString *)mode;

/// Modes: @"none", @"one", @"album", @"all".
- (NSString *)remoteRepeatMode;
- (void)remoteSetRepeatMode:(NSString *)mode;

/// The entries of the shown playlist, as the table orders them.
/// Array of dictionaries with keys: index (NSNumber), title, artist, album
/// (NSString), length (NSNumber seconds), url (NSString), queued, current
/// (NSNumber bool), rating (NSNumber 0-5). Values may be missing when unknown.
- (NSArray<NSDictionary<NSString *, id> *> *)remoteListPlaylist;

/// The entries of the playlist with the given UUID string, in its stored
/// order, with the same keys; nil if there is no such playlist.
- (nullable NSArray<NSDictionary<NSString *, id> *> *)remoteListPlaylistWithID:(NSString *)playlistID NS_SWIFT_NAME(remoteListPlaylist(id:));

/// Every playlist, in tab order: id (NSString UUID), name (NSString), count
/// (NSNumber), shown, playing (NSNumber bool).
- (NSArray<NSDictionary<NSString *, id> *> *)remoteListPlaylists;

/// Shows the playlist with the given UUID string; NO if there is none.
- (BOOL)remoteShowPlaylistWithID:(NSString *)playlistID NS_SWIFT_NAME(remoteShowPlaylist(id:));

/// UUID strings of the shown playlist and of the one playback is in.
- (nullable NSString *)remoteShownPlaylistID;
- (nullable NSString *)remotePlayingPlaylistID;

/// Rates the shown playlist's entry at index, 0-5 (0 removes the rating).
/// NO if the index is invalid.
- (BOOL)remoteSetRating:(NSInteger)rating forEntryAtIndex:(NSInteger)index NS_SWIFT_NAME(remoteSetRating(_:forEntryAt:));

/// Returns the number of entries added.
- (NSInteger)remoteAddToPlaylist:(NSArray<NSString *> *)urls NS_SWIFT_NAME(remoteAdd(toPlaylist:));

- (BOOL)remoteRemoveFromPlaylistAtIndex:(NSInteger)index NS_SWIFT_NAME(remoteRemoveFromPlaylist(at:));
- (BOOL)remotePlayPlaylistEntryAtIndex:(NSInteger)index NS_SWIFT_NAME(remotePlayPlaylistEntry(at:));

/// Returns the entry's new queued state, or nil if the index is invalid.
- (nullable NSNumber *)remoteToggleQueueAtIndex:(NSInteger)index NS_SWIFT_NAME(remoteToggleQueue(at:));

@end

/// Class interface of the framework's RemoteControlServerBridge. The app must
/// not link the framework — its macOS 13 floor gives it hard dependencies on
/// Swift runtime dylibs that don't exist before 13, and dyld loads even
/// weak-linked frameworks eagerly, killing launch on older systems. So the
/// app loads the bundle at runtime, finds the class by name, and talks to it
/// through this protocol, which both sides compile in textually.
API_AVAILABLE(macos(13.0))
@protocol CogRemoteControlServerBridging <NSObject>

/// Starts the MCP server on the given Unix domain socket path. The completion
/// receives an error description, or nil on success.
+ (void)startWithSocketPath:(NSString *)socketPath
                     target:(id<CogRemoteControlTarget>)target
                 completion:(void (NS_SWIFT_SENDABLE ^)(NSString *_Nullable errorDescription))completion;

+ (void)stopWithCompletion:(void (NS_SWIFT_SENDABLE ^_Nullable)(void))completion;

/// Starts the HTTP API on the given TCP port, on loopback or, with allowLAN,
/// on every interface; restarts it if it is running. Requests need the
/// bearer token, except loopback ones when allowTokenlessLocalhost. The
/// completion receives an error description, or nil on success.
+ (void)startHTTPWithPort:(NSInteger)port
                 allowLAN:(BOOL)allowLAN
                    token:(NSString *)token
  allowTokenlessLocalhost:(BOOL)allowTokenlessLocalhost
                   target:(id<CogRemoteControlTarget>)target
               completion:(void (NS_SWIFT_SENDABLE ^)(NSString *_Nullable errorDescription))completion;

+ (void)stopHTTPWithCompletion:(void (NS_SWIFT_SENDABLE ^_Nullable)(void))completion;

@end

NS_ASSUME_NONNULL_END
