/* PluginController */

#import <Foundation/Foundation.h>

#import <CogAudio/Plugin.h>

// The PluginController class is Swift now (PluginController.swift);
// `import CogAudio` sees it through the module's Swift interface, and
// Objective-C callers reach it through CogAudio-Swift.h or the
// CogPluginController protocol via NSClassFromString(@"PluginController").
@class PluginController;
