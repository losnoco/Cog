import CogAudio
import SwiftUI

@MainActor private final class MusicAnalysisPrefs: ObservableObject {
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            TrackAnalysisSettings.setEnabled(enabled)
            refreshSize()
        }
    }
    @Published var keptSize = 0

    init() {
        enabled = TrackAnalysisSettings.isEnabled
        refreshSize()
    }

    func refreshSize() {
        keptSize = TrackAnalysisSettings.keptSize
    }

    func deleteAnalyses() {
        TrackAnalysisSettings.deleteAnalyses()
        refreshSize()
    }
}

/// Music Analysis: off until turned on here, and on-device only.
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
    }

    private var formContent: some View {
        Form {
            Section {
                Toggle(
                    NSLocalizedString("Analyze tracks for tempo, key and loudness", comment: "Music Analysis pref toggle"),
                    isOn: $prefs.enabled
                )
                .disabled(!TrackAnalysisSettings.isAvailable)

                Text(NSLocalizedString(
                    "Cog can find each track’s tempo, beats, key, loudness, sections and instruments, with the Music Understanding models built into macOS.",
                    comment: "Music Analysis pref description"
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                if !TrackAnalysisSettings.isAvailable {
                    Text(NSLocalizedString("Music Analysis requires macOS 27 or later.", comment: "Music Analysis unavailable on this system"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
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
