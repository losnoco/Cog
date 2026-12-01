//  AudioController.m
//  Cog
//
//  Created by Vincent Spader on 8/7/05.
//  Copyright 2005 Vincent Spader. All rights reserved.
//

#import "AudioPlayer.h"

// The AudioPlayer class is Swift now (AudioPlayer.swift); this file keeps
// the output-status notification name and dictionary keys it posts.

NSNotificationName const CogAudioOutputStatusDidChangeNotification = @"CogAudioOutputStatusDidChangeNotification";

NSString *const CogAudioOutputSourceFormatKey = @"sourceFormat";
NSString *const CogAudioOutputSourceCodecKey = @"sourceCodec";
NSString *const CogAudioOutputSourceEncodingKey = @"sourceEncoding";
NSString *const CogAudioOutputRenderFormatKey = @"renderFormat";
NSString *const CogAudioOutputDoPKey = @"dop";
NSString *const CogAudioOutputDeviceNameKey = @"deviceName";
NSString *const CogAudioOutputSystemDefaultKey = @"systemDefault";
NSString *const CogAudioOutputExclusiveKey = @"exclusive";
NSString *const CogAudioOutputVirtualFormatsKey = @"virtualFormats";
NSString *const CogAudioOutputPhysicalFormatsKey = @"physicalFormats";
NSString *const CogAudioOutputModificationsKey = @"modifications";
NSString *const CogAudioOutputTrackGainKey = @"trackGain";
NSString *const CogAudioOutputFittedChannelsKey = @"fittedChannels";
NSString *const CogAudioOutputVolumeKey = @"volume";
NSString *const CogAudioOutputResamplerKey = @"resampler";
NSString *const CogAudioOutputTimeStretchKey = @"timeStretch";
NSString *const CogAudioOutputFreeSurroundKey = @"freeSurround";
NSString *const CogAudioOutputEqualizerKey = @"equalizer";
NSString *const CogAudioOutputCrossfeedKey = @"crossfeed";
NSString *const CogAudioOutputSpatialKey = @"spatial";
NSString *const CogAudioOutputStageActiveKey = @"active";
NSString *const CogAudioOutputStageInputRateKey = @"inputRate";
NSString *const CogAudioOutputStageOutputRateKey = @"outputRate";
NSString *const CogAudioOutputStageQualityKey = @"quality";
NSString *const CogAudioOutputStageEngineKey = @"engine";
NSString *const CogAudioOutputStageTempoKey = @"tempo";
NSString *const CogAudioOutputStagePitchKey = @"pitch";
NSString *const CogAudioOutputStageChannelsKey = @"channels";
NSString *const CogAudioOutputStageChannelConfigKey = @"channelConfig";
NSString *const CogAudioOutputStagePreampKey = @"preamp";
NSString *const CogAudioOutputStageBandFrequenciesKey = @"bandFrequencies";
NSString *const CogAudioOutputStageBandGainsKey = @"bandGains";
NSString *const CogAudioOutputStageCutoffKey = @"cutoff";
NSString *const CogAudioOutputStageFeedKey = @"feed";
NSString *const CogAudioOutputStageSpatialOutputKey = @"spatialOutput";
NSString *const CogAudioOutputStageHeadTrackingKey = @"headTracking";
NSString *const CogAudioOutputTrackGainSourceKey = @"trackGainSource";
NSString *const CogAudioOutputTrackGainPeakLimitedKey = @"trackGainPeakLimited";
NSString *const CogAudioOutputSpatialRefusedKey = @"spatialRefused";
NSString *const CogAudioOutputBufferFramesKey = @"bufferFrames";
NSString *const CogAudioOutputLatencyFramesKey = @"latencyFrames";

NSString *const CogAudioOutputModificationDSDToPCM = @"dsdToPCM";
NSString *const CogAudioOutputModificationHDCD = @"hdcd";
NSString *const CogAudioOutputModificationPrecision = @"precision";
NSString *const CogAudioOutputModificationResampling = @"resampling";
NSString *const CogAudioOutputModificationTrackGain = @"trackGain";
NSString *const CogAudioOutputModificationTimeStretch = @"timeStretch";
NSString *const CogAudioOutputModificationFreeSurround = @"freeSurround";
NSString *const CogAudioOutputModificationEqualizer = @"equalizer";
NSString *const CogAudioOutputModificationCrossfeed = @"crossfeed";
NSString *const CogAudioOutputModificationSpatialAudio = @"spatialAudio";
NSString *const CogAudioOutputModificationChannelLayout = @"channelLayout";
NSString *const CogAudioOutputModificationVolume = @"volume";
