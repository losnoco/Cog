//
//  PlaylistLoader.h
//  Cog
//
//  Created by Vincent Spader on 3/05/07.
//  Copyright 2007 Vincent Spader All rights reserved.
//

#import "PlaylistController.h"
#import "PlaylistView.h"
#import <Cocoa/Cocoa.h>

#import <stdatomic.h>

@class PlaylistController;
@class PlaybackController;
@class PlaylistEntry;

typedef enum {
	kPlaylistM3u,
	kPlaylistPls,
	kPlaylistXml,
} PlaylistType;

@interface PlaylistLoader : NSObject {
	IBOutlet PlaylistController *playlistController;
	IBOutlet NSScrollView *playlistView;
	IBOutlet PlaybackController *playbackController;

	NSOperationQueue *queue;

	NSMutableDictionary *queuedURLs;

	// One load shows its progress at a time; the others wait their turn.
	NSCondition *progressCondition;
	BOOL progressBusy;
}

- (void)initDefaults;

// Clear playlist
- (void)clear:(id)sender;

// Load arrays of urls...
- (NSArray *)addURLs:(NSArray *)urls sort:(BOOL)sort;
- (NSArray *)addURL:(NSURL *)url;
- (NSArray *)insertURLs:(NSArray *)urls atIndex:(NSInteger)index sort:(BOOL)sort;
// Into `playlist`, at `index` (its end when negative), whether or not it is
// shown by the time they are ready; the one shown when nil.
- (NSArray *)insertURLs:(NSArray *)urls atIndex:(NSInteger)index sort:(BOOL)sort intoPlaylist:(Playlist *)playlist;

- (NSArray *)addDatabase;

- (BOOL)addDataStore;

// Save playlist, auto-determines type based on extension. Uses m3u if it cannot be determined.
- (BOOL)save:(NSString *)filename onlySelection:(BOOL)selection;
- (BOOL)save:(NSString *)filename asType:(PlaylistType)type onlySelection:(BOOL)selection;
- (BOOL)saveM3u:(NSString *)filename onlySelection:(BOOL)selection;
- (BOOL)savePls:(NSString *)filename onlySelection:(BOOL)selection;
- (BOOL)saveXml:(NSString *)filename onlySelection:(BOOL)selection;

// Read info for a playlist entry
//- (NSDictionary *)readEntryInfo:(PlaylistEntry *)pe;

- (void)loadInfoForEntries:(NSArray *)entries;
// As loadInfoForEntries:, for entries already loaded once (each marked
// metadataLoaded = NO): what they stored is replaced, not merged into, so a
// tag or cover gone from the file goes from the entry too.
- (void)reloadInfoForEntries:(NSArray *)entries;

// To be dispatched on main thread only
- (void)syncLoadInfoForEntries:(NSArray *)entries;

- (NSArray *)acceptableFileTypes;
- (NSArray *)acceptableContainerTypes;

// Events (passed to playlist controler):
- (void)willInsertURLs:(NSArray *)urls origin:(URLOrigin)origin;
- (void)didInsertURLs:(NSArray *)entries origin:(URLOrigin)origin;
- (void)addURLsInBackground:(NSDictionary *)input;
- (void)insertURLsInBackground:(NSDictionary *)input;

@end
