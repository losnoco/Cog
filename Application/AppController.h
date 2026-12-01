/* AppController */

#import <Cocoa/Cocoa.h>

#ifdef COG_SPARKLE
@class SPUStandardUpdaterController;

@interface SparkleBridge : NSObject
+ (SPUStandardUpdaterController *)sharedStandardUpdaterController;
@end
#endif

// Set while the app is quitting, so playback stops touching the store.
extern BOOL kAppControllerShuttingDown;

// The KVO context AppController registers its observations with.
extern void *kAppControllerContext;

// Sets kAppControllerShuttingDown (a C accessor, for Swift).
extern void CogSetAppControllerShuttingDown(BOOL value);

// The AppController class is Swift now (Application/AppController.swift);
// Objective-C callers reach it through Cog-Swift.h. This header keeps the
// Sparkle bridge and the shutdown flag, and a forward declaration so it
// stays out of the bridging header.
@class AppController;
