# Testing Cog

Use the same runner as GitHub Actions from the repository root. The runner never drives app windows. The fast and extended tiers use generated signals, local files, temporary stores and fake services.

## Setup

Follow the [build instructions](README.md#building-from-source) for the platforms you need. Use full Xcode with the Metal toolchain, Python 3.9 or newer and the recursive submodules. The extended analysis tests need an SDK with MusicUnderstanding and a compatible Mac. The iOS suites need an available iPhone simulator running iOS 18 or later. Having the SDK alone is insufficient.

```zsh
CONFIGURATION=Debug bash Scripts/extract_libraries.sh
iOS/prepare.sh
python3 Scripts/test.py fast
python3 Scripts/test.py extended
```

The selections are disjoint. Omit the iOS setup for a Mac-only run. The runner picks an iPhone on the newest installed runtime. Set `COG_SIMULATOR_ID` to a UDID from `xcrun simctl list devices available` to select another device. It waits for the simulator to boot, then shuts it down on exit only if it started it.

| Selection | CI trigger | Checks |
| --- | --- | --- |
| fast | Push to main, PR targeting main, manual | Mac app logic, remote control, engine, playlists on both platforms, plugin registration and short decodes, Terrain timing |
| extended | Nightly at 05:17 UTC on Mac and 06:17 UTC on iOS, manual | Ring stress, high-rate conversions, long playback and analysis, cold plugin startup, container and seek matrix, waveform scans |
| hardware | Manual dispatch to a self-hosted Mac labeled `cog-audio` | Default device playback, exclusive output on a separate device, spatial output, offscreen Metal rendering and simulator playback |

The two workflows preserve their existing builds and upload Xcode test results for seven days. Select a tier under **Run workflow**. Hardware tests can emit sound and temporarily change output formats. Use an idle test machine with a separate output and supply its unambiguous name in the Mac workflow's device field. The exclusive suite refuses the system default. Other playback tests exercise the default output. After an interruption verify that the device is released and the original format is restored before reusing it.

```zsh
python3 Scripts/test.py hardware --list
COG_EXCLUSIVE_TEST_DEVICE='Dedicated USB DAC' python3 Scripts/test.py hardware --platform macos
python3 Scripts/test.py hardware --platform ios
```

## Reproduce a failure

Match the checkout, Xcode version, platform and destination printed by CI. Use the name printed by `--list`. Select a whole suite, class or method. The ring reference test and beat generator use fixed seed `0xC06`.

```zsh
python3 Scripts/test.py fast --platform macos --list
python3 Scripts/test.py fast --only CogApp/RemoteControlTests
python3 Scripts/test.py fast --platform ios --only CogPlaylist/PlaylistStoreTests
python3 Scripts/test.py extended --only CogPlugins/CogPluginsTests/testAWaveformOfATruncatedFileEndsWhereItsAudioDoes
```

Each run creates a unique directory under `TestResults/`. Open its `.xcresult` bundles in Xcode to inspect failures, skips, durations and logs. A failing assertion, missing test, skip or empty selection returns a nonzero status. A hardware skip indicates missing coverage. Check device capabilities before interpreting it as a product defect. The plugin startup check runs alone in a fresh test process and retains its two-second budget. Record host load and simulator state when investigating timing failures.

The Mac app tests compile the production remote control sources into the headless `CogAppTests` target. They use a fake player and an ephemeral URL session. The simulator tests compile selected iOS app sources through `iOS/generate_plugins_project.py`. Regenerate after adding a plugin test file. Run the test script for tier selection. Running every test directly in Xcode also selects real device tests.

## Adding tests and samples

1. For every bug fix, reproduce the failure, run the smallest relevant test before and after the change, and record the result. Check exact samples on passthrough paths and explain tolerances for DSP. Bound waits and use isolated data.
2. Add a zero-argument Swift XCTest method named `test…` in the appropriate test directory. Keep the class declaration and its tests together. New tests default to fast. Assign hardware and extended methods or entire classes in [Scripts/test.py](Scripts/test.py). Check the selection with `--list` before running. Keep device access out of unattended runs.
3. For a visual fix, cover the underlying logic and document the manual check with the starting state, steps, expected appearance, actual result and platform. Leave it marked pending until a person checks it. For example, close a Quick Look preview during a metadata read and confirm playback stays stopped. Never automate GUI interaction.
4. Use a generated signal when possible. For binary fixtures, confirm redistribution rights and record the origin, rights, byte count and SHA-256 in the [manifest](iOS/CogPluginsTests/Corpus/manifest.json). Use a simple filename and a new immutable object for every revision. Keep old objects so older commits still work.

Only a publisher needs rclone. After reviewing the file and its rights, publish from a separate staging folder. For a sample named `tone.flac`, use the following commands in that folder.

```zsh
digest=$(shasum -a 256 tone.flac | cut -d ' ' -f 1)
wc -c tone.flac
rclone copyto --immutable tone.flac "r2:losnoco-assets/cog/test-corpus/$digest/tone.flac"
```

The extended waveform selection runs `python3 Scripts/test-corpus.py` before building. It verifies cached files, fetches missing or corrupt files from [the public asset host](https://assets.losno.co/) and checks size and digest before replacement. A verified cache works offline. Run this command yourself before using the corpus from Xcode. The simulator receives the files in its test bundle. Commit only the manifest and test code.

The truncated FLAC covers waveform behavior when the advertised duration exceeds the available audio. It does not exercise the Monkey’s Audio decoder. Add codec-specific samples separately when redistribution is permitted.

## Playlist toolbar clearance on macOS (#575)

Start with the toolbar and playlist tabs visible, column headers enabled and no pane above the playlist.
Toggle Show Playlist Tabs several times, resize the window, then repeat with a pane docked above the playlist.
Relaunch with tabs hidden. The column headers should sit directly below the toolbar or the upper pane,
with no transparent gap or clipping. Showing tabs should move the headers down by one 30-point row.

The playlist layout passed a manual check on macOS 27.3. Verification on the reporter’s macOS 15.7.5 is pending.

## Playlist and window text formatting

Start with default templates and a playlist with fully tagged tracks, a track with only an artist,
and an untagged file. On macOS enable Simple Playlist, then open Settings → Text Formatting.
On iPhone and iPad open Settings → Playlist → Text Formatting. Check that the defaults show title
or filename, artist and album with a separator only when both exist, and duration when available.

Edit A to `{rawTitle}`, B to `[Track {track}] {artist}`, and C to a fixed label. Check the preview,
save, and scroll through rows with and without those tags. Empty slots should collapse without
resizing the artwork, and a reused row should show its text again. Try a long C in a narrow window.
An incomplete template should show an error and leave the saved text in use. Reset and verify the defaults.

On macOS expand Template Reference in Spanish and resize Settings to a narrow width. Prose and
the Common Fields heading should share a left edge. Each selectable code block should sit below
its explanation, and long lines should wrap within the section. Manual result is pending.

In Get Info, turn on Show raw tags for a track with a custom tag. Right-click its row on macOS
or touch and hold it on iPhone and iPad. Copy Tag Name should copy the full name and Copy Tag
Value should copy the full displayed value, including any text clipped by the row. Choose
Copy as Template and paste directly into Text Formatting. The preview should show the tag value.
A track missing the tag should hide the slot if there are no other populated fields. On macOS,
check that the Playlist Text note identifies the Simple Playlist setting and that the saved
template applies when that layout is enabled. The user accepted the build after it was launched
on macOS and RuxPhone. iPad verification is pending.

On macOS play a tagged track and toggle View → Toggle Toolbar Style in the main and regular Mini
windows. The integrated style should show separate title and subtitle. The expanded style should
show both separated by an em dash, or a lone value without a dash. Pause to check that the text
stays, then stop and check that the title returns to Cog. Save edited templates while a track is
playing and check that both windows update.

Manual result on macOS, iPhone, and iPad is pending.
