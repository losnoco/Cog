//
//  AppController.m
//  Cog
//
//  The AppController class is Swift now (AppController.swift). This file
//  keeps the KVO context, the shutdown flag, and the Sparkle bridge.
//

#import "AppController.h"

void *kAppControllerContext = &kAppControllerContext;

BOOL kAppControllerShuttingDown = NO;

void CogSetAppControllerShuttingDown(BOOL value) {
	kAppControllerShuttingDown = value;
}

#ifdef COG_SPARKLE
#import <Sparkle/Sparkle.h>

@implementation SparkleBridge

+ (SPUStandardUpdaterController *)sharedStandardUpdaterController {
	static SPUStandardUpdaterController *sharedStandardUpdaterController_ = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		sharedStandardUpdaterController_ = [[SPUStandardUpdaterController alloc] initWithUpdaterDelegate: nil userDriverDelegate: nil];
	});
	return sharedStandardUpdaterController_;
}
@end
#endif
