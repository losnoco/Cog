import CogAudio
import SwiftUI

@MainActor private final class MusicAnalysisPrefs: ObservableObject {
    @Published var enabled: Bool {
        didSet {
            // Not again when it follows a change made elsewhere.
            guard enabled != oldValue, enabled != TrackAnalysisSettings.isEnabled else { return }
            TrackAnalysisSettings.setEnabled(enabled)
        }
    }
    @Published var keptSize = 0

    init() {
        enabled = TrackAnalysisSettings.isEnabled
        refreshSize()
    }

    /// Measures off the main thread: the folder can hold an analysis for
    /// every track in the library.
    func refreshSize() {
        Task {
            let size = await Task.detached(priority: .utility) { TrackAnalysisSettings.keptSize }.value
            keptSize = size
        }
    }

    /// Turned on or off elsewhere, as from the Info Inspector.
    func refreshEnabled() {
        let now = TrackAnalysisSettings.isEnabled
        if enabled != now { enabled = now }
    }

    func deleteAnalyses() {
        TrackAnalysisSettings.deleteAnalyses()
    }
}

/// Music Analysis: off until turned on here, and on-device only. Listed
/// only on macOS 27 and later, which have Music Understanding.
struct MusicAnalysisPaneView: View {
    @StateObject private var prefs = MusicAnalysisPrefs()

    var body: some View {
        Group {
            if #available(macOS 13.0, *) {
                formContent.formStyle(.grouped)
            } else {
                formContent.padding()
            }
        }
        .onAppear { prefs.refreshSize() }
        // An analysis kept or deleted while the pane is open.
        .onReceive(NotificationCenter.default.publisher(for: TrackAnalysisSettings.keptAnalysesDidChangeNotification)) { _ in
            prefs.refreshSize()
        }
        .onReceive(NotificationCenter.default.publisher(for: TrackAnalysisSettings.didChangeNotification)) { _ in
            prefs.refreshEnabled()
        }
    }

    private var formContent: some View {
        Form {
            Section {
                Toggle(
                    NSLocalizedString("Analyze tracks for tempo, key and loudness", comment: "Music Analysis pref toggle"),
                    isOn: $prefs.enabled
                )

                Text(NSLocalizedString(
                    "Cog can find each track’s tempo, beats, key, loudness, sections and instruments, with the Music Understanding models built into macOS.",
                    comment: "Music Analysis pref description"
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NSLocalizedString("Everything stays on this Mac", comment: "Music Analysis privacy heading"))
                            .bold()
                        Text(NSLocalizedString(
                            "Tracks are analyzed inside Cog, on this Mac, by models that come with macOS. Your music and what is found in it are never sent anywhere: not to Apple, not to Cog’s developers, not to anyone.",
                            comment: "Music Analysis privacy statement"
                        ))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "lock.fill")
                        .foregroundColor(.accentColor)
                }
            }

            Section {
                Text(NSLocalizedString(
                    "Results are kept on this Mac, so a track is analyzed only once. Turning Music Analysis off deletes them.",
                    comment: "Music Analysis storage note"
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                HStack {
                    Text(String(
                        format: NSLocalizedString("Kept analyses: %@", comment: "Music Analysis storage size"),
                        ByteCountFormatter.string(fromByteCount: Int64(prefs.keptSize), countStyle: .file)
                    ))
                    Spacer()
                    Button(NSLocalizedString("Delete Analyses", comment: "Music Analysis delete button")) {
                        prefs.deleteAnalyses()
                    }
                    .disabled(prefs.keptSize == 0)
                }
            }
        }
    }
}
