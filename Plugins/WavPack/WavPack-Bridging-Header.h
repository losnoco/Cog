//
//  WavPack-Bridging-Header.h
//  WavPack
//
//  The C APIs the Swift decoder reads through, plus the wavpack macros that
//  do not import into Swift.
//

#import <Foundation/Foundation.h>

#define ChunkHeader WavPackChunkHeader
#import <wavpack.h>

#import <sys/sysctl.h>

static const int WavPackOpenStreaming = OPEN_STREAMING;
static const int WavPackOpenDSDNative = OPEN_DSD_NATIVE;
static const int WavPackOpenAltTypes = OPEN_ALT_TYPES;
static const int WavPackOpenThreadsShift = OPEN_THREADS_SHFT;
static const int WavPackModeLossless = MODE_LOSSLESS;
static const int WavPackModeFloat = MODE_FLOAT;
