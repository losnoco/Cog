//
//  PlaybackController.m
//  Cog
//
//  The PlaybackController class is Swift now (PlaybackController.swift).
//  This file keeps the playback notification names and makeRGInfo, which
//  many files reference.
//

#import "PlaybackController.h"
#import "PlaylistEntry.h"

extern BOOL kAppControllerShuttingDown;

BOOL CogAppControllerShuttingDown(void) {
	return kAppControllerShuttingDown;
}

NSNotificationName CogPlaybackDidBeginNotificiation = @"CogPlaybackDidBeginNotificiation";
NSNotificationName CogPlaybackDidPauseNotificiation = @"CogPlaybackDidPauseNotificiation";
NSNotificationName CogPlaybackDidResumeNotificiation = @"CogPlaybackDidResumeNotificiation";
NSNotificationName CogPlaybackDidStopNotificiation = @"CogPlaybackDidStopNotificiation";
NSNotificationName CogPlaybackWillResetPositionNotification = @"CogPlaybackWillResetPositionNotification";

NSNotificationName CogPlaybackDidPrebufferNotification = @"CogPlaybackDidPrebufferNotification";

NSDictionary *makeRGInfo(PlaylistEntry *pe) {
	NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
	if(pe.replayGainAlbumGain != 0)
		[dictionary setObject:@(pe.replayGainAlbumGain) forKey:@"replayGainAlbumGain"];
	if(pe.replayGainAlbumPeak != 0)
		[dictionary setObject:@(pe.replayGainAlbumPeak) forKey:@"replayGainAlbumPeak"];
	if(pe.replayGainTrackGain != 0)
		[dictionary setObject:@(pe.replayGainTrackGain) forKey:@"replayGainTrackGain"];
	if(pe.replayGainTrackPeak != 0)
		[dictionary setObject:@(pe.replayGainTrackPeak) forKey:@"replayGainTrackPeak"];
	if(pe.soundcheck && pe.soundcheck.length != 0)
		[dictionary setObject:@(pe.soundcheckVolume) forKey:@"soundcheck"];
	if(pe.volume != 1)
		[dictionary setObject:@(pe.volume) forKey:@"volume"];
	return dictionary;
}
