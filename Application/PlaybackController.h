/* PlaybackController */

#import <Cocoa/Cocoa.h>

// The PlaybackController class is Swift now (Application/PlaybackController.swift);
// Objective-C callers reach it through Cog-Swift.h. This header keeps the
// playback notification names and makeRGInfo, which many files use, and a
// forward declaration so it stays out of the bridging header.
@class PlaybackController;
@class PlaylistEntry;

extern NSNotificationName CogPlaybackDidBeginNotificiation;
extern NSNotificationName CogPlaybackDidPauseNotificiation;
extern NSNotificationName CogPlaybackDidResumeNotificiation;
extern NSNotificationName CogPlaybackDidStopNotificiation;
extern NSNotificationName CogPlaybackWillResetPositionNotification;
extern NSNotificationName CogPlaybackDidPrebufferNotification;

extern NSDictionary *makeRGInfo(PlaylistEntry *pe);

// Whether the app is quitting (reads kAppControllerShuttingDown).
extern BOOL CogAppControllerShuttingDown(void);
