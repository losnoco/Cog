import SwiftUI

private final class PlaylistPrefs: ObservableObject {
    private var isActive = true

    @Published var openingFilesBehavior: String {
        didSet { guard isActive else { return }; UserDefaults.standard.set(openingFilesBehavior, forKey: "openingFilesBehavior") }
    }
    @Published var openingFilesAlteredBehavior: String {
        didSet { guard isActive else { return }; UserDefaults.standard.set(openingFilesAlteredBehavior, forKey: "openingFilesAlteredBehavior") }
    }
    @Published var readCueSheetsInFolders: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(readCueSheetsInFolders, forKey: "readCueSheetsInFolders") }
    }
    @Published var readPlaylistsInFolders: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(readPlaylistsInFolders, forKey: "readPlaylistsInFolders") }
    }
    @Published var addOtherFilesInFolders: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(addOtherFilesInFolders, forKey: "addOtherFilesInFolders") }
    }
    @Published var resumePlaybackOnStartup: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(resumePlaybackOnStartup, forKey: "resumePlaybackOnStartup") }
    }
    @Published var resetPlaylistOnQuit: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(resetPlaylistOnQuit, forKey: "resetPlaylistOnQuit") }
    }
    @Published var quitOnNaturalStop: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(quitOnNaturalStop, forKey: "quitOnNaturalStop") }
    }
    @Published var stopWhenQueueEmpties: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(stopWhenQueueEmpties, forKey: "stopWhenQueueEmpties") }
    }
    @Published var boldPlayingTrack: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(boldPlayingTrack, forKey: "boldPlayingTrack") }
    }
    @Published var playlistSimpleLayout: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(playlistSimpleLayout, forKey: "playlistSimpleLayout") }
    }
    @Published var playlistSimpleLayoutArt: Bool {
        didSet { guard isActive else { return }; UserDefaults.standard.set(playlistSimpleLayoutArt, forKey: "playlistSimpleLayoutArt") }
    }
    @Published var playlistSimpleLayoutNumbering: String {
        didSet { guard isActive else { return }; UserDefaults.standard.set(playlistSimpleLayoutNumbering, forKey: "playlistSimpleLayoutNumbering") }
    }
    @Published var tagEditorChapterRows: String {
        didSet { guard isActive else { return }; UserDefaults.standard.set(tagEditorChapterRows, forKey: "tagEditorChapterRows") }
    }

    deinit { isActive = false }

    init() {
        let d = UserDefaults.standard
        openingFilesBehavior = d.string(forKey: "openingFilesBehavior") ?? "enqueueAndPlay"
        openingFilesAlteredBehavior = d.string(forKey: "openingFilesAlteredBehavior") ?? "enqueue"
        readCueSheetsInFolders = d.bool(forKey: "readCueSheetsInFolders")
        readPlaylistsInFolders = d.bool(forKey: "readPlaylistsInFolders")
        addOtherFilesInFolders = d.bool(forKey: "addOtherFilesInFolders")
        resumePlaybackOnStartup = d.bool(forKey: "resumePlaybackOnStartup")
        resetPlaylistOnQuit = d.bool(forKey: "resetPlaylistOnQuit")
        quitOnNaturalStop = d.bool(forKey: "quitOnNaturalStop")
        stopWhenQueueEmpties = d.bool(forKey: "stopWhenQueueEmpties")
        boldPlayingTrack = d.bool(forKey: "boldPlayingTrack")
        playlistSimpleLayout = d.bool(forKey: "playlistSimpleLayout")
        playlistSimpleLayoutArt = d.bool(forKey: "playlistSimpleLayoutArt")
        playlistSimpleLayoutNumbering = d.string(forKey: "playlistSimpleLayoutNumbering") ?? "off"
        tagEditorChapterRows = d.string(forKey: "tagEditorChapterRows") ?? "ask"
    }
}

@MainActor private let chapterRowsOptions: [(label: LocalizedStringKey, value: String)] = [
    ("Ask", "ask"),
    ("Rebuild the rows", "rebuild"),
    ("Keep the rows", "keep"),
]

@MainActor private let behaviorOptions: [(label: LocalizedStringKey, value: String)] = [
    ("Clear Playlist and Play", "clearAndPlay"),
    ("Enqueue", "enqueue"),
    ("Enqueue and Play", "enqueueAndPlay"),
]

struct PlaylistPaneView: View {
    @StateObject private var prefs = PlaylistPrefs()

    var body: some View {
        if #available(macOS 13.0, *) {
            formContent.formStyle(.grouped)
        } else {
            formContent.padding()
        }
    }

    private var formContent: some View {
        Form {
            Section {
                Picker("Normally:", selection: $prefs.openingFilesBehavior) {
                    ForEach(behaviorOptions, id: \.value) { opt in
                        Text(opt.label).tag(opt.value)
                    }
                }
                Picker("With modifiers:", selection: $prefs.openingFilesAlteredBehavior) {
                    ForEach(behaviorOptions, id: \.value) { opt in
                        Text(opt.label).tag(opt.value)
                    }
                }

            } header: {
                Text("When opening files").bold()
            } footer: {
                Text("Modifiers are either ⇧ or ⌃⌘")
            }

            Section {
                Toggle("Read cue sheets", isOn: $prefs.readCueSheetsInFolders)
                Toggle("Read playlists", isOn: $prefs.readPlaylistsInFolders)
                Toggle("Add other files in same folder", isOn: $prefs.addOtherFilesInFolders)
            } header: {
                Text("When adding folders").bold()
            }

            Toggle("Resume playback on startup", isOn: $prefs.resumePlaybackOnStartup)
            Toggle("Reset playlist on quit", isOn: $prefs.resetPlaylistOnQuit)
            Toggle("Quit when playback completes", isOn: $prefs.quitOnNaturalStop)
            Toggle("Stop when the queue empties", isOn: $prefs.stopWhenQueueEmpties)
            Toggle("Show the playing track in bold", isOn: $prefs.boldPlayingTrack)
            Toggle("Use the simple playlist layout", isOn: $prefs.playlistSimpleLayout)
            Toggle("Show album art in the simple layout", isOn: $prefs.playlistSimpleLayoutArt)
                .disabled(!prefs.playlistSimpleLayout)
            Picker("Numbers in the simple layout:", selection: $prefs.playlistSimpleLayoutNumbering) {
                Text("None").tag("off")
                Text("Position in the playlist").tag("position")
                Text("Track number").tag("track")
            }
            .disabled(!prefs.playlistSimpleLayout)

            Section {
                Picker("Playlist rows:", selection: $prefs.tagEditorChapterRows) {
                    ForEach(chapterRowsOptions, id: \.value) { opt in
                        Text(opt.label).tag(opt.value)
                    }
                }
            } header: {
                Text("When saving tags changes a file's chapters").bold()
            }
        }
    }
}
