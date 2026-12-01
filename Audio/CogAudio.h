//
//  CogAudio.h
//  CogAudio
//
//  Umbrella header for the CogAudio framework module. Every public header
//  must be listed here, so `import CogAudio` (Swift) and `@import CogAudio;`
//  (Objective-C) see the whole public interface.
//

#import <Foundation/Foundation.h>

FOUNDATION_EXPORT double CogAudioVersionNumber;
FOUNDATION_EXPORT const unsigned char CogAudioVersionString[];

// Plugin contract and player
#import <CogAudio/Plugin.h>
#import <CogAudio/PluginController.h>
#import <CogAudio/RedundantPlaylistDataStore.h>
#import <CogAudio/Status.h>
#import <CogAudio/Helper.h>
#import <CogAudio/AudioPlayer.h>
// AudioSource, AudioContainer, AudioDecoder, AudioMetadataReader and
// AudioPropertiesReader are Swift now: `import CogAudio` sees them through
// the module's Swift interface, and their public headers forward to
// CogAudio-Swift.h for Objective-C callers that import them directly.

// Utilities
#import <CogAudio/CogExceptionCatching.h>
#import <CogAudio/CoreAudioUtils.h>
#import <CogAudio/soxr.h>

// Audio formats and processing shared with the plugins and the engine
#import <CogAudio/AudioChunk.h>
// ChunkList is Swift now: `import CogAudio` sees it through the module's
// Swift interface; Objective-C callers reach it via CogAudio-Swift.h.
#import <CogAudio/CogEqualizer.h>
#import <CogAudio/FSurroundFilter.h>

// Visualization: VisualizationController, MIDIVisualizationController,
// MIDIEvent and SCVisEvent are Swift now; `import CogAudio` sees them through
// the module's Swift interface, Objective-C callers via CogAudio-Swift.h.

// Engine real-time core
#import <CogAudio/CogRing.h>
#import <CogAudio/CogRender.h>
