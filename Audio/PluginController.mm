//
//  PluginController.mm
//  CogAudio Framework
//
//  The PluginController class is Swift now (PluginController.swift). This
//  file keeps guess_encoding_of_string, the C-linkage helper the plugins
//  call to decode tag bytes of unknown encoding.
//

#import <Foundation/Foundation.h>

#import "Plugin.h"

NSString *guess_encoding_of_string(const char *input) {
	NSString *ret = @"";
	if(input && *input) {
		@try {
			ret = [NSString stringWithUTF8String:input];
		}
		@catch(NSException *e) {
			ret = nil;
		}
		if(!ret) {
			// This method is incredibly slow
			NSData *stringData = [NSData dataWithBytes:input length:strlen(input)];
			[NSString stringEncodingForData:stringData encodingOptions:nil convertedString:&ret usedLossyConversion:nil];
			if(!ret) {
				ret = @"";
			}
		}
	}
	return ret;
}
