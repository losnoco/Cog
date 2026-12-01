//
//  Use this file to import your target's public headers that you would like to expose to Swift.
//

#import <CogAudio/Status.h>
#import <MASShortcut/Shortcut.h>
// Before the headers that pull in Cog-Swift.h, so FileIconCell's superclass
// is declared when the generated interface references it.
#import "ImageTextCell.h"
// Imported textually (quoted project path, not a framework module import):
// pulling in the CogRemoteControl clang module would also load its Swift
// module, whose macOS 13 floor the 10.15 app can't satisfy.
#import "CogRemoteControl/CogRemoteControlTarget.h"
#import "Application/AppController.h"
#import "Application/PlaybackController.h"
#import "Playlist/PlaylistController.h"
#import "Playlist/PlaylistLoader.h"
#import "ThirdParty/OpenURLPanel/OpenURLPanel.h"
#import "Utils/SQLiteStore.h"
#import "Utils/MIDIPluginState.h"
#import "Shortcuts.h"
#import "Utils/SandboxBroker.h"
#import "ThirdParty/avif/source/AVIFDecoder.h"
#import "Playlist/PlaylistControllerEnums.h"
#import "Preferences/MIDIConfig.h"
#import "Equalizer/EqualizerWindowController.h"
#import "Visualization/ProjectMView.h"
#import <MetalKit/MetalKit.h>
#import "Visualization/SCView.h"
#import <File_Extractor/fex.h>
#import "Visualization/ThirdParty/deadbeef/analyzer.h"
