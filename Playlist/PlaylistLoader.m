//
//  PlaylistLoader.m
//  Cog
//
//  Created by Vincent Spader on 3/05/07.
//  Copyright 2007 Vincent Spader All rights reserved.
//

#include <objc/runtime.h>

#include <mach/semaphore.h>

#import "Cog-Swift.h"
#import <CoreData/CoreData.h>

#import "AppController.h"
#import "PlaylistController.h"
#import "PlaylistEntry.h"
#import "PlaylistLoader.h"

#import "NSFileHandle+CreateFile.h"

#import "CogAudio/AudioPlayer.h"
#import "CogAudio/CogAudio-Swift.h"


#import "CogURLNormalization.h"



#import "SQLiteStore.h"

#import "Logging.h"

#import "NSDictionary+Merge.h"

#import "RedundantPlaylistDataStore.h"

#import "SandboxBroker.h"

#import <CogAudio/Plugin.h>

@import Sentry;


/// The sandbox broker grants the expander its access to folders and files.
/// CogSandboxBroker is the plugin-facing contract; the broker is Swift now,
/// and this category declares the conformance the old .m class extension did.
@interface SandboxBroker (PlaylistExpanderSandbox) <PlaylistExpanderSandbox, CogSandboxBroker>
@end

@implementation SandboxBroker (PlaylistExpanderSandbox)

- (const void *_Nullable)beginAccessToFolder:(NSURL *)url {
	return [self beginFolderAccess:url];
}

- (void)endAccess:(const void *_Nullable)handle {
	[self endFolderAccess:handle];
}

- (void)addFolder:(NSURL *)url {
	[self addFolderIfMissing:url];
}

- (void)addFile:(NSURL *)url {
	[self addFileIfMissing:url];
}

@end

@implementation PlaylistLoader

- (id)init {
	self = [super init];
	if(self) {
		[self initDefaults];

		queue = [NSOperationQueue new];
		[queue setMaxConcurrentOperationCount:8];

		queuedURLs = [NSMutableDictionary new];

		progressCondition = [NSCondition new];

		// What a plugin raises reading or opening a file is reported, and the
		// file counts as unreadable.
		PluginCalls.exceptionHandler = ^(NSException *exception, NSURL *url) {
			DLog(@"Exception caught while reading %@: %@", url, exception);
			[SentrySDK captureException:exception];
		};
	}

	return self;
}

- (void)initDefaults {
	NSDictionary *defaultsDictionary = @{ @"readCueSheetsInFolders": @NO,
		                                  @"readPlaylistsInFolders": @NO,
		                                  @"addOtherFilesInFolders": @NO };

	[[NSUserDefaults standardUserDefaults] registerDefaults:defaultsDictionary];
}

- (BOOL)save:(NSString *)filename onlySelection:(BOOL)selection {
	NSString *ext = [filename pathExtension];
	if([ext isEqualToString:@"pls"]) {
		return [self save:filename asType:kPlaylistPls onlySelection:selection];
	} else {
		return [self save:filename asType:kPlaylistM3u onlySelection:selection];
	}
}

- (BOOL)save:(NSString *)filename asType:(PlaylistType)type onlySelection:(BOOL)selection {
	if(type == kPlaylistM3u) {
		return [self saveM3u:filename onlySelection:selection];
	} else if(type == kPlaylistPls) {
		return [self savePls:filename onlySelection:selection];
	} else if(type == kPlaylistXml) {
		return [self saveXml:filename onlySelection:selection];
	}

	return NO;
}

- (NSString *)relativePathFrom:(NSString *)filename toURL:(NSURL *)entryURL {
	NSString *basePath = [[[filename stringByStandardizingPath] stringByDeletingLastPathComponent] stringByAppendingString:@"/"];

	if([entryURL isFileURL]) {
		// We want relative paths.
		NSMutableString *entryPath = [[[entryURL path] stringByStandardizingPath] mutableCopy];

		[entryPath replaceOccurrencesOfString:basePath withString:@"" options:(NSAnchoredSearch | NSLiteralSearch | NSCaseInsensitiveSearch) range:NSMakeRange(0, [entryPath length])];
		if([entryURL fragment]) {
			[entryPath appendString:@"#"];
			[entryPath appendString:[entryURL fragment]];
		}

		return entryPath;
	} else {
		// Write [entryURL absoluteString] to file
		return [entryURL absoluteString];
	}
}

- (BOOL)saveM3u:(NSString *)filename onlySelection:(BOOL)selection {
	NSFileHandle *fileHandle = [NSFileHandle fileHandleForWritingAtPath:filename createFile:YES];
	if(!fileHandle) {
		ALog(@"Error saving m3u!");
		return NO;
	}
	[fileHandle truncateFileAtOffset:0];
	[fileHandle writeData:[@"#\n" dataUsingEncoding:NSUTF8StringEncoding]];

	NSArray *playlist = selection ? [playlistController selectedObjects] : [playlistController arrangedObjects];
	
	for(PlaylistEntry *pe in playlist) {
		NSString *path = [self relativePathFrom:filename toURL:pe.url];
		[fileHandle writeData:[[path stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
	}

	[fileHandle closeFile];

	return YES;
}

- (BOOL)savePls:(NSString *)filename onlySelection:(BOOL)selection {
	NSFileHandle *fileHandle = [NSFileHandle fileHandleForWritingAtPath:filename createFile:YES];
	if(!fileHandle) {
		return NO;
	}
	[fileHandle truncateFileAtOffset:0];

	[fileHandle writeData:[[NSString stringWithFormat:@"[playlist]\nnumberOfEntries=%lu\n\n", (unsigned long)[[playlistController content] count]] dataUsingEncoding:NSUTF8StringEncoding]];

	NSArray *playlist = selection ? [playlistController selectedObjects] : [playlistController arrangedObjects];
	
	int i = 1;
	for(PlaylistEntry *pe in playlist) {
		NSString *path = [self relativePathFrom:filename toURL:pe.url];
		NSString *entry = [NSString stringWithFormat:@"File%i=%@\n", i, path];

		[fileHandle writeData:[entry dataUsingEncoding:NSUTF8StringEncoding]];
		i++;
	}

	[fileHandle writeData:[@"\nVERSION=2" dataUsingEncoding:NSUTF8StringEncoding]];
	[fileHandle closeFile];

	return YES;
}

NSMutableDictionary *dictionaryWithPropertiesOfObject(id obj, NSArray *filterList) {
	NSMutableDictionary *dict = [NSMutableDictionary dictionary];

	Class class = [obj class];

	do {
		unsigned count;
		objc_property_t *properties = class_copyPropertyList(class, &count);

		for(int i = 0; i < count; i++) {
			NSString *key = [NSString stringWithUTF8String:property_getName(properties[i])];
			if([filterList containsObject:key]) continue;

			Class classObject = NSClassFromString([key capitalizedString]);
			if(classObject) {
				id subObj = dictionaryWithPropertiesOfObject([obj valueForKey:key], filterList);
				[dict setObject:subObj forKey:key];
			} else {
				id value = [obj valueForKey:key];
				if(value) [dict setObject:value forKey:key];
			}
		}

		free(properties);

		if(count) break;

		class = [class superclass];
	} while(class);

	return dict;
}

- (BOOL)saveXml:(NSString *)filename onlySelection:(BOOL)selection {
	NSFileHandle *fileHandle = [NSFileHandle fileHandleForWritingAtPath:filename createFile:YES];
	if(!fileHandle) {
		return NO;
	}
	[fileHandle truncateFileAtOffset:0];

	NSArray *filterList = @[@"display", @"length", @"path", @"filename", @"status", @"statusMessage", @"spam", @"lengthText", @"positionText", @"stopAfter", @"shuffleIndex", @"index", @"current", @"queued", @"currentPosition", @"queuePosition", @"error", @"removed", @"URL", @"albumArt", @"playlist"];

	NSMutableDictionary *albumArtSet = [NSMutableDictionary new];

	NSMutableArray *topLevel = [NSMutableArray new];

	NSArray *playlist = selection ? [playlistController selectedObjects] : [playlistController arrangedObjects];
	
	for(PlaylistEntry *pe in playlist) {
		BOOL error = [pe error];

		NSMutableDictionary *dict = dictionaryWithPropertiesOfObject(pe, filterList);

		NSString *path = [self relativePathFrom:filename toURL:pe.url];

		[dict setObject:path forKey:@"URL"];
		NSData *albumArt = [dict objectForKey:@"albumArtInternal"];
		if(albumArt) {
			[dict removeObjectForKey:@"albumArtInternal"];
			NSString *hash = [albumArt MD5];
			if(![albumArtSet objectForKey:hash])
				[albumArtSet setObject:albumArt forKey:hash];
			[dict setObject:hash forKey:@"albumArt"];
		}

		if(error)
			[dict removeObjectForKey:@"metadataLoaded"];

		[topLevel addObject:dict];
	}

	// The queue as positions in what is written; entries queued from
	// elsewhere stay out.
	NSMutableArray *queueList = [NSMutableArray new];

	for(PlaylistEntry *pe in [playlistController queueList]) {
		NSUInteger position = [playlist indexOfObjectIdenticalTo:pe];
		if(position != NSNotFound) [queueList addObject:@(position)];
	}

	NSDictionary *dictionary = @{@"albumArt": albumArtSet, @"queue": queueList, @"items": topLevel};

	NSError *err;

	NSData *data = [NSPropertyListSerialization dataWithPropertyList:dictionary format:NSPropertyListXMLFormat_v1_0 options:0 error:&err];

	[fileHandle writeData:data];

	[fileHandle closeFile];

	return YES;
}

static inline void dispatch_sync_reentrant(dispatch_queue_t queue, dispatch_block_t block) {
	if(dispatch_queue_get_label(queue) == dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL)) {
		block();
	} else {
		dispatch_sync(queue, block);
	}
}

// Waits until no other load shows its progress, then takes the turn. A
// background thread sleeps on the condition: its run loop has no sources, so
// running it would return at once and spin a core for as long as the other
// load takes. The main thread keeps its run loop going while it waits, as the
// load it waits on makes trips to the main queue.
- (void)beginProgress:(NSString *)localizedDescription {
	[progressCondition lock];
	if([NSThread isMainThread]) {
		while(progressBusy) {
			[progressCondition unlock];
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
			[progressCondition lock];
		}
	} else {
		while(progressBusy) {
			[progressCondition wait];
		}
	}
	progressBusy = YES;
	[progressCondition unlock];

	dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
		self->playbackController.progressOverall = [NSProgress progressWithTotalUnitCount:100000];
		self->playbackController.progressOverall.localizedDescription = localizedDescription;
	});
}

- (void)completeProgress {
	dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
		if(self->playbackController.progressJob) {
			[self->playbackController.progressJob setCompletedUnitCount:100000];
			self->playbackController.progressJob = nil;
		}
		[self->playbackController.progressOverall setCompletedUnitCount:100000];
		self->playbackController.progressOverall = nil;
	});

	[progressCondition lock];
	progressBusy = NO;
	[progressCondition broadcast];
	[progressCondition unlock];
}

- (void)beginProgressJob:(NSString *)localizedDescription percentOfTotal:(double)percent {
	dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
		NSUInteger jobCount = (NSUInteger)ceil(1000.0 * percent);
		self->playbackController.progressJob = [NSProgress progressWithTotalUnitCount:100000];
		self->playbackController.progressJob.localizedDescription = localizedDescription;
		[self->playbackController.progressOverall addChild:self->playbackController.progressJob withPendingUnitCount:jobCount];
	});
}

- (void)completeProgressJob {
	dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
		[self->playbackController.progressJob setCompletedUnitCount:100000];
		self->playbackController.progressJob = nil;
	});
}

- (void)setProgressStatus:(double)status {
	if(status >= 0) {
		dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
			NSUInteger jobCount = (NSUInteger)ceil(1000.0 * status);
			[self->playbackController.progressOverall setCompletedUnitCount:jobCount];
		});
	} else {
		[self completeProgress];
	}
}

- (void)setProgressJobStatus:(double)status {
	if(status >= 0) {
		dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
			NSUInteger jobCount = (NSUInteger)ceil(1000.0 * status);
			[self->playbackController.progressJob setCompletedUnitCount:jobCount];
		});
	} else {
		[self completeProgressJob];
	}
}

// Tags loading in the background have a progress of their own, apart from
// the adding of files, so neither waits for the other. Each job adds its
// entries to it, to be read and then applied, and it goes once all are done.
- (NSProgress *)beginMetadataJob:(NSUInteger)count {
	__block NSProgress *job;
	dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
		NSProgress *overall = self->playbackController.progressMetadata;
		BOOL started = !overall;
		if(started) {
			overall = [NSProgress progressWithTotalUnitCount:0];
			overall.localizedDescription = NSLocalizedString(@"ProgressActionLoadingMetadata", @"");
		}
		overall.totalUnitCount += count;
		job = [NSProgress progressWithTotalUnitCount:count * 2];
		[overall addChild:job withPendingUnitCount:count];
		if(started) {
			self->playbackController.progressMetadata = overall;
		}
	});
	return job;
}

- (void)advanceMetadataJob:(NSProgress *)job by:(int64_t)units {
	dispatch_async(dispatch_get_main_queue(), ^{
		job.completedUnitCount += units;
	});
}

- (void)completeMetadataJob:(NSProgress *)job {
	dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
		job.completedUnitCount = job.totalUnitCount;
		NSProgress *overall = self->playbackController.progressMetadata;
		if(overall && overall.completedUnitCount >= overall.totalUnitCount) {
			self->playbackController.progressMetadata = nil;
		}
	});
}

- (NSDictionary *)initialCueInfoForURL:(NSURL *)url {
	if(![PlaylistEntryInfo isCueSheetTrackURL:url]) {
		return nil;
	}
	return [PlaylistEntryInfo infoForURL:url];
}

- (NSArray *)insertURLs:(NSArray *)urls atIndex:(NSInteger)index sort:(BOOL)sort {
	return [self insertURLs:urls atIndex:index sort:sort intoPlaylist:nil];
}

- (NSArray *)insertURLs:(NSArray *)urls atIndex:(NSInteger)index sort:(BOOL)sort intoPlaylist:(Playlist *)playlist {
	NSDictionary *xmlData = nil;

	double progress;
	double progressstep;

	// Before taking a turn, so there is none to give back: completing here
	// would end another load's progress while it runs.
	if(!urls) {
		return @[];
	}

	[self beginProgress:NSLocalizedString(@"ProgressActionLoader", @"")];

	[self beginProgressJob:NSLocalizedString(@"ProgressSubActionLoaderListingFiles", @"") percentOfTotal:20.0];

	id<SentrySpan> mainTask = [SentrySDK startTransactionWithName:@"Loading playlist entries" operation:@"Main task"];

	// Folders listed, containers opened, and what results de-duplicated,
	// ordered and filtered: CogPlaylist's PlaylistExpander, step by step, with
	// progress and a Sentry span for each.
	PlaylistExpander *expander = [PlaylistExpander new];
	expander.sandbox = [SandboxBroker sharedSandboxBroker];
	expander.readsCueSheetsInFolders = [[NSUserDefaults standardUserDefaults] boolForKey:@"readCueSheetsInFolders"];
	expander.readsPlaylistsInFolders = [[NSUserDefaults standardUserDefaults] boolForKey:@"readPlaylistsInFolders"];
	expander.addsOtherFilesInFolders = [[NSUserDefaults standardUserDefaults] boolForKey:@"addOtherFilesInFolders"];
	expander.progress = ^(double status) {
		[self setProgressJobStatus:status];
	};

	id<SentrySpan> sandboxTask = [mainTask startChildWithOperation:@"Initial Sandbox sweep" description:@"Attempt load the files into the Sandbox storage, or locate them if they're already in storage"];
	NSDictionary *expandedURLs = [expander expand:urls];
	[sandboxTask finish];

	[self completeProgressJob];

	progress = 0.0;

	DLog(@"Expanded urls: %@", expandedURLs);

	[self beginProgressJob:NSLocalizedString(@"ProgressSubActionLoaderFilteringContainerFiles", @"") percentOfTotal:20.0];

	NSDictionary *loadedURLs = @{};
	if([expandedURLs count]) {
		id<SentrySpan> containerTask = [mainTask startChildWithOperation:@"Process paths for containers"];
		loadedURLs = [expander openContainers:expandedURLs];
		[containerTask finish];
	}
	for(NSURL *xmlURL in expander.xmlPlaylistURLs) {
		xmlData = [XmlContainer entriesForContainerURL:xmlURL];
	}

	[self completeProgressJob];

	if([loadedURLs count] > 0) {
		[self beginProgressJob:NSLocalizedString(@"ProgressSubActionLoaderFilteringFiles", @"") percentOfTotal:20.0];
	} else {
		[self setProgressStatus:60.0];
	}

	id<SentrySpan> filterTask = [mainTask startChildWithOperation:@"Filtering URLs for dupes and supported tracks"];
	NSArray *validURLs = [expander validURLsFrom:loadedURLs sort:sort];
	[filterTask finish];

	if([loadedURLs count] > 0) {
		[self completeProgressJob];
	}

	DLog(@"Valid urls: %@", validURLs);

	progress = 0.0;


	// Create actual entries
	int count = (int)[validURLs count];
	if(xmlData) count += [[xmlData objectForKey:@"entries"] count];

	// no valid URLs, or they use an unsupported URL scheme
	if(!count) {
		[self completeProgress];
		return @[];
	}

	[self beginProgressJob:NSLocalizedString(@"ProgressSubActionLoaderAddingEntries", @"") percentOfTotal:20.0];

	progressstep = 100.0 / (double)(count);

	__block id<SentrySpan> addTask = [mainTask startChildWithOperation:@"Add entries to playlist" description:[NSString stringWithFormat:@"Adding %lu entries to the playlist", [validURLs count]]];

	// What containers read of their tracks while opening them, which the
	// entries take as they are added rather than being read again.
	NSDictionary<NSURL *, NSDictionary *> *trackInfo = expander.trackInfo;

	NSInteger i = 0;
	__block NSMutableArray *entries = [NSMutableArray arrayWithCapacity:count];
	NSMutableArray *preloadedEntryInfo = [NSMutableArray new];
	// Made on the main queue many at a time, not with a trip there each.
	const NSUInteger batchSize = 256;
	for(NSUInteger batchStart = 0, urlCount = [validURLs count]; batchStart < urlCount; batchStart += batchSize) {
		NSArray *batch = [validURLs subarrayWithRange:NSMakeRange(batchStart, MIN(batchSize, urlCount - batchStart))];
		NSInteger batchIndex = MAX(index, 0) + i;

		// Cue sheet tracks' own tags, read off the main queue.
		NSMutableArray *batchInfo = [NSMutableArray arrayWithCapacity:[batch count]];
		for(NSURL *url in batch) {
			NSDictionary *entryInfo = trackInfo[url];
			if(!entryInfo) entryInfo = [self initialCueInfoForURL:url];
			[batchInfo addObject:entryInfo ?: [NSNull null]];
		}

		dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
			id<SentrySpan> addItemTask = nil;
			if(addTask) {
				addItemTask = [addTask startChildWithOperation:@"Add items on main queue" description:[NSString stringWithFormat:@"%lu tracks", (unsigned long)[batch count]]];
			}
			NSManagedObjectContext *moc = self->playlistController.persistentContainer.viewContext;
			NSInteger position = batchIndex;
			NSUInteger infoIndex = 0;
			for(NSURL *url in batch) {
				PlaylistEntry *pe = [NSEntityDescription insertNewObjectForEntityForName:@"PlaylistEntry" inManagedObjectContext:moc];
				pe.url = url;
				pe.index = position++;
				pe.rawTitle = [[url path] lastPathComponent];
				pe.queuePosition = -1;
				[entries addObject:pe];

				id entryInfo = batchInfo[infoIndex++];
				if(entryInfo != [NSNull null]) {
					[preloadedEntryInfo addObject:@[pe, entryInfo]];
				}
			}
			[addItemTask finish];
		});

		i += [batch count];

		progress += progressstep * [batch count];
		[self setProgressJobStatus:progress];
	}

	[addTask finish];

	// Where the playlist file's entries start among those made
	NSInteger j = i;

	if(xmlData) {
		for(NSDictionary *entry in [xmlData objectForKey:@"entries"]) {
			__block PlaylistEntry *pe;

			dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
				pe = [NSEntityDescription insertNewObjectForEntityForName:@"PlaylistEntry" inManagedObjectContext:self->playlistController.persistentContainer.viewContext];
				[pe setValuesForKeysWithDictionary:entry];
				pe.index = MAX(index, 0) + i;
				pe.queuePosition = -1;
			});

			[entries addObject:pe];

			++i;
		}
	}

	[self completeProgress];

	dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
		BOOL selectsInsertedObjects = [self->playlistController selectsInsertedObjects];
		[self->playlistController setSelectsInsertedObjects:NO];
		@try {
			[self->playlistController insertEntries:entries atIndex:index intoPlaylist:playlist];
			// Apply cue metadata only after the array controller owns each managed
			// object. Otherwise it can miss the per-entry KVO changes and reused row
			// bindings may display the final cue title for every inserted track.
			NSMutableArray *preloadedEntries = [NSMutableArray arrayWithCapacity:[preloadedEntryInfo count]];
			for(NSArray *preloadedInfo in preloadedEntryInfo) {
				PlaylistEntry *pe = preloadedInfo[0];
				[pe setMetadata:preloadedInfo[1]];
				[preloadedEntries addObject:pe];
			}
			[self->playlistController firstSawTracksWithoutReload:preloadedEntries];
		}
		@finally {
			[self->playlistController setSelectsInsertedObjects:selectsInsertedObjects];
		}
	});

	if(xmlData && [[xmlData objectForKey:@"queue"] count]) {
		dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
			[self->playlistController emptyQueueList:self];

			NSMutableArray *queued = [NSMutableArray new];
			for(NSNumber *index in [xmlData objectForKey:@"queue"]) {
				NSInteger indexVal = [index intValue] + j;
				[queued addObject:[entries objectAtIndex:indexVal]];
			}
			[self->playlistController addEntriesToQueue:queued];
		});
	}
	
	[mainTask finish];

	// Clear the selection, where they went into the table
	dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
		if([entries count] && [entries[0] playlist] == self->playlistController.shownPlaylist) {
			[self->playlistController setSelectionIndexes:[NSIndexSet indexSet]];
		}
	});

	{
		NSMutableArray *entriesNeedingInfo = [NSMutableArray new];
		for(PlaylistEntry *pe in entries) {
			if(![pe metadataLoaded]) {
				[entriesNeedingInfo addObject:pe];
			}
		}

		if(![entriesNeedingInfo count]) {
			[self->playlistController commitPersistentStoreAsync];
			[self->playlistController performSelectorOnMainThread:@selector(updateTotalTime) withObject:nil waitUntilDone:NO];
			return entries;
		}

		NSArray *arrayFirst = @[[entriesNeedingInfo objectAtIndex:0]];
		NSMutableArray *arrayRest = [entriesNeedingInfo mutableCopy];
		[arrayRest removeObjectAtIndex:0];

		[self beginProgress:NSLocalizedString(@"ProgressActionLoadingMetadata", @"")];
		[self beginProgressJob:NSLocalizedString(@"ProgressSubActionLoadingMetadata", @"") percentOfTotal:50.0];

		[self performSelectorOnMainThread:@selector(syncLoadInfoForEntries:) withObject:arrayFirst waitUntilDone:YES];

		progressstep = 100.0 / (double)([entriesNeedingInfo count]);
		progress = progressstep;
		[self setProgressJobStatus:progress];

		if([arrayRest count])
			[self performSelectorInBackground:@selector(loadInfoForEntries:) withObject:arrayRest];
		else
			[self->playlistController commitPersistentStoreAsync];

		[self completeProgress];

		return entries;
	}
}

- (void)loadInfoForEntries:(NSArray *)entries {
	[self loadInfoForEntries:entries replacing:NO];
}

- (void)reloadInfoForEntries:(NSArray *)entries {
	[self loadInfoForEntries:entries replacing:YES];
}

- (void)loadInfoForEntries:(NSArray *)entries replacing:(BOOL)replacing {
	NSMutableDictionary *queueThisJob = [NSMutableDictionary new];
	for(PlaylistEntry *pe in entries) {
		if(!pe || !pe.urlString || ![pe.urlString length] || pe.deLeted || pe.metadataLoaded) continue;

		NSString *path = pe.urlString;
		NSMutableArray *entrySet = [queueThisJob objectForKey:path];
		if(!entrySet) {
			entrySet = [NSMutableArray new];
			[entrySet addObject:pe];
			[queueThisJob setObject:entrySet forKey:path];
		} else {
			[entrySet addObject:pe];
		}
	}

	@synchronized(queuedURLs) {
		if([queuedURLs count]) {
			for(NSString *key in [queueThisJob allKeys]) {
				if([queuedURLs objectForKey:key]) {
					[queueThisJob removeObjectForKey:key];
				}
			}
		}
	}

	if(![queueThisJob count]) {
		size_t count;
		@synchronized (queuedURLs) {
			count = [queuedURLs count];
		}
		if(!count) {
			[playlistController performSelectorOnMainThread:@selector(updateTotalTime) withObject:nil waitUntilDone:NO];
		}
		return;
	}

	// Counted from now, while it waits for any job before it
	NSProgress *job = [self beginMetadataJob:[queueThisJob count]];

	size_t count = 0;
	do {
		@synchronized(queuedURLs) {
			count = [queuedURLs count];
		}
		if(count) usleep(5000);
	} while(count > 0);

	@synchronized(queuedURLs) {
		[queuedURLs addEntriesFromDictionary:queueThisJob];
	}

	NSLock *outLock = [NSLock new];
	NSMutableArray *outArray = [NSMutableArray new];
	Class dataStoreClass = NSClassFromString(@"RedundantPlaylistDataStore"); // CogAudio
	RedundantPlaylistDataStore *dataStore = [dataStoreClass new];

	__block NSLock *weakLock = outLock;
	__block NSMutableArray *weakArray = outArray;
	__block RedundantPlaylistDataStore *weakDataStore = dataStore;

	__block NSMutableDictionary *uniquePathsEntries = [NSMutableDictionary new];
	// The paths whose tags would not read.
	NSMutableArray *unreadKeys = [NSMutableArray new];

	__block id<SentrySpan> mainTask = [SentrySDK startTransactionWithName:@"Loading tags" operation:@"Main tag operation"];

	{
		__block NSLock *blockLock = [NSLock new];
		__block NSMutableArray *blockInputs = [[queueThisJob allKeys] mutableCopy];
		for(size_t i = 0, j = [blockInputs count]; i < j; ++i) {
			NSBlockOperation *op = [NSBlockOperation new];
			[op addExecutionBlock:^{
				@autoreleasepool {
					[blockLock lock];
					NSString *key = [blockInputs objectAtIndex:0];
					[blockInputs removeObjectAtIndex:0];
					[blockLock unlock];

					NSURL *url = [PlaylistEntry urlForPath:key];

					NSString *message = [NSString stringWithFormat:@"Loading metadata for %@", url];
					DLog(@"%@", message);
					id<SentrySpan> childTask = nil;
					if(mainTask) {
						childTask = [mainTask startChildWithOperation:@"Load single tag" description:message];
					}

					@try {
						NSDictionary *entryInfo = [PlaylistEntryInfo infoForURL:url];
						if(entryInfo == nil) {
							[weakLock lock];
							[unreadKeys addObject:key];
							[weakLock unlock];
							return;
						}
						
						[weakLock lock];
						@autoreleasepool {
							entryInfo = [weakDataStore coalesceEntryInfo:entryInfo];
						}
						[weakArray addObject:key];
						[weakArray addObject:entryInfo];
						[uniquePathsEntries setObject:[NSMutableArray new] forKey:key];
						[weakLock unlock];

						if(childTask) {
							[childTask finish];
						}
					}
					@catch(NSException *e) {
						DLog(@"Exception thrown while reading tags: %@", e);
						if(e) {
							[SentrySDK captureException:e];
						} else {
							[SentrySDK captureMessage:[NSString stringWithFormat:@"Null exception caught while reading tags for URL: %@", url]];
						}
						if(childTask) {
							[childTask finishWithStatus:kSentrySpanStatusInternalError];
						}
					}
					@finally {
						[self advanceMetadataJob:job by:1];
					}
				}
			}];

			[queue addOperation:op];
		}
	}

	[queue waitUntilAllOperationsAreFinished];

	id<SentrySpan> finalTask = [mainTask startChildWithOperation:@"Apply tags to storage"];

	NSManagedObjectContext *moc = playlistController.persistentContainer.viewContext;

	NSPredicate *hasUrlPredicate = [NSPredicate predicateWithFormat:@"urlString != nil && urlString != %@", @""];
	NSPredicate *deletedPredicate = [NSPredicate predicateWithFormat:@"deLeted == NO || deLeted == nil"];

	NSCompoundPredicate *predicate = [NSCompoundPredicate andPredicateWithSubpredicates:@[deletedPredicate, hasUrlPredicate]];

	[moc performBlockAndWait:^{
		NSFetchRequest *request = [NSFetchRequest fetchRequestWithEntityName:@"PlaylistEntry"];
		request.predicate = predicate;

		NSError *error;
		NSArray *results = [moc executeFetchRequest:request error:&error];

		if(results && [results count] > 0) {
			for(PlaylistEntry *pe in results) {
				NSMutableArray *entrySet = [uniquePathsEntries objectForKey:pe.urlString];
				if(entrySet) {
					[entrySet addObject:pe];
				}
			}
		}
	}];

	// Applied on the main queue many at a time, with their play counts
	// looked up together and their rows redrawn together.
	const size_t applyBatch = 128 * 2;
	for(size_t start = 0, j = [outArray count]; start < j; start += applyBatch) {
		size_t end = MIN(start + applyBatch, j);
		PlaylistController *playlistController = self->playlistController;
		dispatch_sync_reentrant(dispatch_get_main_queue(), ^{
			NSMutableArray *firstSeen = [NSMutableArray new];
			NSMutableIndexSet *batchRows = [NSMutableIndexSet new];
			for(size_t i = start; i < end; i += 2) {
				NSString *entryKey = [outArray objectAtIndex:i];
				NSDictionary *entryInfo = [outArray objectAtIndex:i + 1];
				NSArray *entrySet = [uniquePathsEntries objectForKey:entryKey];
				if(entrySet) {
					for(PlaylistEntry *pe in entrySet) {
						[pe setMetadata:entryInfo replacing:replacing];
						NSInteger row = [playlistController rowForEntry:pe];
						if(row != NSNotFound) {
							[batchRows addIndex:row];
						}
					}
					if([entrySet count] > 0) {
						[firstSeen addObject:entrySet[0]];
					}
				}
			}
			[playlistController firstSawTracksWithoutReload:firstSeen];
			if([batchRows count]) {
				NSTableView *tableView = [self->playlistView documentView];
				[tableView reloadDataForRowIndexes:batchRows columnIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, [[tableView tableColumns] count])]];
			}
			job.completedUnitCount += (end - start) / 2;
		});
	}

	[self->playlistController commitPersistentStoreAsync];

	// An entry whose tags would not read keeps none, to be tried again, but
	// whoever waits for them is told the wait is over: playing such an entry
	// held on to the track before it for two seconds, until the wait for
	// its tags gave up, while the playlist already showed it as playing.
	if([unreadKeys count]) {
		NSMutableArray *unread = [NSMutableArray new];
		for(NSString *key in unreadKeys) {
			[unread addObjectsFromArray:[queueThisJob objectForKey:key]];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			for(PlaylistEntry *pe in unread) {
				[[NSNotificationCenter defaultCenter] postNotificationName:CogPlaylistEntryMetadataLoadedNotification object:pe];
			}
		});
	}

	[playlistController performSelectorOnMainThread:@selector(updateTotalTime) withObject:nil waitUntilDone:NO];

	@synchronized(queuedURLs) {
		[queuedURLs removeObjectsForKeys:[queueThisJob allKeys]];
	}

	// Tags that would not read were never applied
	[self completeMetadataJob:job];
	
	[finalTask finish];
	[mainTask finish];
}

// To be called on main thread only
- (void)syncLoadInfoForEntries:(NSArray *)entries {
	NSMutableIndexSet *update_indexes = [NSMutableIndexSet new];
	long i, j;
	NSMutableIndexSet *load_info_indexes = [NSMutableIndexSet new];

	i = 0;
	j = 0;
	for(PlaylistEntry *pe in entries) {
		long idx = j++;

		if([pe metadataLoaded]) continue;

		NSInteger row = [self->playlistController rowForEntry:pe];
		if(row != NSNotFound) [update_indexes addIndex:row];
		[load_info_indexes addIndex:idx];

		++i;
	}

	if(!i) {
		[self->playlistController updateTotalTime];
		return;
	}
	
	__block id<SentrySpan> mainTask = [SentrySDK startTransactionWithName:@"Load tags synchronously" operation:@"Main task"];

	[load_info_indexes enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *_Nonnull stop) {
		PlaylistEntry *pe = [entries objectAtIndex:idx];

		DLog(@"Loading metadata for %@", pe.url);
		id<SentrySpan> childTask = nil;
		if(mainTask) {
			childTask = [mainTask startChildWithOperation:@"Load single tag" description:[NSString stringWithFormat:@"Loading tag for: %@", pe.urlString]];
		}

		@try {
			NSDictionary *entryInfo = [PlaylistEntryInfo infoForURL:pe.url];
			if(entryInfo == nil)
				return;
			
			[pe setMetadata:entryInfo];
			[playlistController firstSawTrack:pe];
			
			if(childTask) {
				[childTask finish];
			}
		}
		@catch(NSException *e) {
			DLog(@"Exception thrown while reading tag synchronously: %@", e);
			if(e) {
				[SentrySDK captureException:e];
			} else {
				[SentrySDK captureMessage:[NSString stringWithFormat:@"Null exception caught while reading tags for URL: %@", pe.url]];
			}
			if(childTask) {
				[childTask finishWithStatus:kSentrySpanStatusInternalError];
			}
		}
	}];
	
	[mainTask finish];

	[self->playlistController updateTotalTime];

	{
		unsigned long columns = [[[self->playlistView documentView] tableColumns] count];
		[self->playlistView.documentView reloadDataForRowIndexes:update_indexes columnIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, columns)]];
	}
}

- (void)clear:(id)sender {
	[playlistController clear:sender];
}

- (NSArray *)addURLs:(NSArray *)urls sort:(BOOL)sort {
	return [self insertURLs:urls atIndex:(int)[[playlistController content] count] sort:sort];
}

- (NSArray *)addURL:(NSURL *)url {
	if(!url) return @[];
	return [self insertURLs:@[url] atIndex:(int)[[playlistController content] count] sort:NO];
}

- (BOOL)addDataStore {
	BOOL dataMigrated = [[NSUserDefaults standardUserDefaults] boolForKey:@"metadataMigrated"];

	NSPersistentContainer *pc = playlistController.persistentContainer;
	if(pc) {
		NSManagedObjectContext *moc = pc.viewContext;

		NSError *error = nil;
		if(![ArtworkStore.shared loadAllAndReturnError:&error]) {
			ALog(@"Error fetching AlbumArtwork objects: %@\n%@", [error localizedDescription], [error userInfo]);
			abort();
		}

		// Entries from before there were playlists go into the first.
		[Playlist adoptOrphansInContext:moc];

		NSFetchRequest *request = [NSFetchRequest fetchRequestWithEntityName:@"PlaylistEntry"];

		NSSortDescriptor *sortDescriptor = [[NSSortDescriptor alloc] initWithKey:@"index" ascending:YES];

		request.sortDescriptors = @[sortDescriptor];

		NSArray *results = [moc executeFetchRequest:request error:&error];
		if(!results) {
			ALog(@"Error fetching PlaylistEntry objects: %@\n%@", [error localizedDescription], [error userInfo]);
			abort();
		}

		// The playlist shown last, or else the one playing, or the first.
		Playlist *shown = nil;
		NSString *shownUUID = [[NSUserDefaults standardUserDefaults] stringForKey:@"shownPlaylist"];
		NSUUID *uuid = shownUUID ? [[NSUUID alloc] initWithUUIDString:shownUUID] : nil;
		if(uuid) shown = [Playlist playlistWithUUID:uuid inContext:moc];
		if(!shown) {
			for(PlaylistEntry *pe in results) {
				if(pe.current && !pe.deLeted) {
					shown = pe.playlist;
					break;
				}
			}
		}
		if(!shown) shown = [[Playlist playlistsInContext:moc] firstObject];

		if([results count] == 0) {
			[playlistController showPlaylist:shown];
			return NO;
		}

		NSMutableArray *resultsCopy = [results mutableCopy];

		NSMutableIndexSet *pruneSet = [NSMutableIndexSet new];
		NSUInteger index = 0;
		for(PlaylistEntry *pe in resultsCopy) {
			if(pe.deLeted || !pe.urlString || ![pe.urlString length]) {
				[pruneSet addIndex:index];
				[moc deleteObject:pe];
			}
			++index;
		}
		[resultsCopy removeObjectsAtIndexes:pruneSet];

		/* Older versions stored whatever the drop handed them, which for a drag
		 * from some sources is a file reference URL. Resolve those back to real
		 * paths now, while the referenced files are presumably still around. */
		BOOL urlsNormalized = NO;
		for(PlaylistEntry *pe in resultsCopy) {
			NSString *normalized = CogNormalizeURLStringIfNeeded(pe.urlString);
			if(normalized) {
				DLog(@"Normalizing stored file reference URL %@ to %@", pe.urlString, normalized);
				pe.urlString = normalized;
				urlsNormalized = YES;
			}
			normalized = CogNormalizeURLStringIfNeeded(pe.trashUrlString);
			if(normalized) {
				pe.trashUrlString = normalized;
				urlsNormalized = YES;
			}
		}

		if(!dataMigrated) {
			for(PlaylistEntry *pe in resultsCopy) {
				pe.metadataLoaded = NO;
			}
		}

		if([pruneSet count] || urlsNormalized || !dataMigrated) {
			[playlistController commitPersistentStoreAsync];
		}

		results = [NSArray arrayWithArray:resultsCopy];

		[playlistController showPlaylist:shown];

		[playlistController readQueueFromDataStore];

		if(!dataMigrated && [results count]) {
			[self performSelectorInBackground:@selector(loadInfoForEntries:) withObject:results];
		}

		[[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"metadataMigrated"];

		return YES;
	}
	return NO;
}

- (NSArray *)addDatabase {
	SQLiteStore *store = [SQLiteStore sharedStore];

	int64_t count = [store playlistGetCountCached];

	NSInteger i = 0;
	NSMutableArray *entries = [NSMutableArray arrayWithCapacity:count];

	for(i = 0; i < count; ++i) {
		PlaylistEntry *pe = [store playlistGetCachedItem:i];

		pe.queuePosition = -1;

		[entries addObject:pe];
	}

	NSIndexSet *is = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, [entries count])];

	[playlistController insertObjectsUnsynced:entries atArrangedObjectIndexes:is];

	count = [store queueGetCount];

	if(count) {
		[playlistController emptyQueueListUnsynced];

		NSMutableArray *queued = [NSMutableArray new];
		for(i = 0; i < count; ++i) {
			NSInteger indexVal = [store queueGetEntry:i];
			[queued addObject:[entries objectAtIndex:indexVal]];
		}
		[playlistController addEntriesToQueue:queued];
	}

	// Clear the selection
	[playlistController setSelectionIndexes:[NSIndexSet indexSet]];

	if([entries count]) {
		[self performSelectorInBackground:@selector(loadInfoForEntries:) withObject:entries];
	}

	return entries;
}

- (NSArray *)acceptableFileTypes {
	return [[self acceptableContainerTypes] arrayByAddingObjectsFromArray:[AudioPlayer fileTypes]];
}

- (NSArray *)acceptableContainerTypes {
	return [AudioPlayer containerTypes];
}

- (void)willInsertURLs:(NSArray *)urls origin:(URLOrigin)origin {
	[playlistController willInsertURLs:urls origin:origin playlist:playlistController.shownPlaylist];
}
- (void)didInsertURLs:(NSArray *)urls origin:(URLOrigin)origin {
	[playlistController didInsertURLs:urls origin:origin];
}

- (void)addURLsInBackground:(NSDictionary *)input {
	[playlistController addURLsInBackground:input];
}

- (void)insertURLsInBackground:(NSDictionary *)input {
	[playlistController insertURLsInBackground:input];
}

@end
