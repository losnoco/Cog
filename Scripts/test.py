#!/usr/bin/env python3
"""Run the same headless test selections locally and on GitHub Actions."""
import argparse
import atexit
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PROJECTS = {
    'CogApp': ('.', 'CogAppTests', ['macos']),
    'CogAudio': ('Audio', 'CogAudioTests', ['macos']),
    'CogPlaylist': ('CogPlaylist', 'Tests', ['macos', 'ios']),
    'CogPlugins': ('iOS', 'CogPluginsTests', ['ios']),
}
HARDWARE = {
    'PlaybackEngineTests', 'DeviceOutputTests', 'ExclusiveDeviceTests',
    'SpatialAudioTests/testTheMixerRendersTheBedOnTheDefaultDevice',
    'SpatialAudioTests/testPausedSpatialOutputSuspendsTheDevice',
    'SpatialAudioTests/testPausedStereoAfterSpatialSurroundSuspendsTheDevice',
    'CogPluginsTests/testAWAVFilePlaysToTheEnd',
}
EXTENDED = {
    'TrackAnalyzerTests', 'MP3SeekAccuracyTests',
    'StreamConverterTests/testRepeatOne48kTo384kIsSeamless',
    'StreamConverterTests/testRepeatOne44kTo384kIsSeamless',
    'StreamConverterTests/testRepeatOne44kTo48kIsSeamless',
    'StreamConverterTests/testARateChangeKeepsEveryTracksLength',
    'PumpTests/testASeekBackToTheStartRestartsTheDecoder',
    'PumpTests/testASeekFlushesTheDeviceSideAndMarksTheNewPosition',
    'PumpTests/testRepeatOneReachesTheRendererSeamlessly',
    'CogRingTests/testConcurrentTransferIsLosslessAndOrdered',
    'CogRingTests/testConcurrentFlushesOnlySkipForward',
    'CogPluginsTests/testAWaveformOfATruncatedFileEndsWhereItsAudioDoes',
    'CogPluginsTests/testAWaveformScanCoversTheWholeTrack',
    'CogPluginsTests/testPCMContainersPreserveSampleRatesAndFrameCounts',
    'CogPluginsTests/testPluginSetupIsQuick',
}


def inventory(folder):
    # Match the repository's XCTest classes, including multiple classes per file.
    for path in sorted(folder.glob('*.swift')):
        suite = None
        for line in path.read_text().splitlines():
            declaration = re.match(r'(?:final )?class (\w+): .*TestCase', line)
            if declaration:
                suite = declaration[1]
            method = re.match(r'\s*(?:@MainActor\s+)?func (test\w+)\(\)', line)
            if method:
                if not suite:
                    raise ValueError(f'Unknown suite in {path}')
                yield suite, method[1]


def tier_for(suite, method):
    keys = {suite, f'{suite}/{method}'}
    if HARDWARE & keys:
        return 'hardware'
    if EXTENDED & keys:
        return 'extended'
    return 'fast'


def simulator():
    devices = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', 'available', '-j']))
    requested = os.getenv('COG_SIMULATOR_ID')
    candidates = []
    for runtime, group in devices['devices'].items():
        version = re.search(r'iOS-(\d+)-(\d+)', runtime)
        if not version or int(version[1]) < 18:
            continue
        for device in group:
            if requested and device['udid'] != requested:
                continue
            if requested or device['name'].startswith('iPhone'):
                candidates.append((int(version[1]), int(version[2]), device))
    if not candidates:
        sys.exit('No matching iOS 18+ simulator. Check xcrun simctl list devices available.')
    device = max(candidates, key=lambda item: item[:2])[2]
    udid = device['udid']
    # Let system services finish starting before measuring a fresh plugin process.
    if device['state'] == 'Shutdown':
        subprocess.run(['xcrun', 'simctl', 'boot', udid], check=True)
        atexit.register(subprocess.call, ['xcrun', 'simctl', 'shutdown', udid])
    subprocess.run(['xcrun', 'simctl', 'bootstatus', udid], check=True, timeout=180)
    return udid


def run_tests(project, scheme, destination, tests, results):
    bundle = results / (scheme + '.xcresult')
    print(f'{scheme} on {destination}: {len(tests)} tests', flush=True)
    build_scheme = 'CogAppTests' if scheme == 'CogApp' else scheme
    command = ['xcodebuild', 'test', '-quiet', '-project', str(project), '-scheme', build_scheme,
               '-destination', destination, '-parallel-testing-enabled', 'NO',
               '-test-timeouts-enabled', 'YES', '-default-test-execution-time-allowance', '120',
               '-resultBundlePath', str(bundle), 'CODE_SIGN_IDENTITY=-', 'DEVELOPMENT_TEAM=']
    if scheme == 'CogApp':
        command += ['-derivedDataPath', os.getenv('COG_APP_TEST_BUILD', str(ROOT / 'TestResults' / 'DerivedData'))]
    command += [f'-only-testing:{scheme}Tests/{test}' for test in tests]
    with tempfile.TemporaryDirectory(prefix='CogTests-') as cache:
        env = dict(os.environ, TEST_RUNNER_COG_TEST_CACHE=cache)
        status = subprocess.call(command, env=env)
    if not bundle.exists():
        return False
    summary = json.loads(subprocess.check_output(
        ['xcrun', 'xcresulttool', 'get', 'test-results', 'summary', '--path', str(bundle)]))
    duration = summary.get('finishTime', 0) - summary.get('startTime', 0)
    print(f"{bundle} ({duration:.1f}s): {summary.get('passedTests')} passed, {summary.get('failedTests')} failed, "
          f"{summary.get('skippedTests')} skipped", flush=True)
    for failure in summary.get('testFailures', []):
        print(failure.get('testName'), failure.get('failureText'))
    if summary.get('totalTestCount') != len(tests):
        print(f"Expected {len(tests)} tests, discovered {summary.get('totalTestCount')}", file=sys.stderr)
        return False
    # Spatial output may be unavailable even on the designated hardware runner.
    passed = summary.get('passedTests', 0)
    skipped = summary.get('skippedTests', 0)
    if any(test.startswith('SpatialAudioTests/testPaused') for test in tests) and skipped:
        print('Some device checks were unavailable. See the result bundle for details.')
    return status == 0 and passed == len(tests)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tier', choices=['fast', 'extended', 'hardware'])
    parser.add_argument('--platform', choices=['macos', 'ios', 'all'], default='all')
    parser.add_argument('--only', help='Scheme, Scheme/Class or Scheme/Class/testMethod')
    parser.add_argument('--list', action='store_true')
    args = parser.parse_args()
    os.chdir(ROOT)
    groups = {}
    for scheme, (directory, source, platforms) in PROJECTS.items():
        for suite, method in inventory(ROOT / directory / source):
            if tier_for(suite, method) != args.tier:
                continue
            name = f'{scheme}/{suite}/{method}'
            if args.only and not (name + '/').startswith(args.only + '/'):
                continue
            # Isolate process-wide plugin registration and cold-start timing.
            batch = suite if suite == 'TagWriterRegistryTests' else 'main'
            if method == 'testPluginSetupIsQuick':
                batch = 'startup'
            for platform in platforms:
                if args.platform in ('all', platform):
                    groups.setdefault((platform, scheme, batch), []).append(f'{suite}/{method}')
    if not groups:
        parser.error('No matching tests in this tier and platform')
    if args.list:
        for (platform, scheme, batch), tests in groups.items():
            for test in tests:
                print(platform, scheme + '/' + test)
        return
    if args.tier == 'hardware':
        device = os.getenv('COG_EXCLUSIVE_TEST_DEVICE', '').strip()
        if args.platform != 'ios' and not device:
            parser.error('Name a dedicated non-default output in COG_EXCLUSIVE_TEST_DEVICE')
        os.environ['TEST_RUNNER_COG_EXCLUSIVE_TEST_DEVICE'] = device
    if any('testAWaveformOfATruncated' in test for tests in groups.values() for test in tests):
        subprocess.run([sys.executable, 'Scripts/test-corpus.py'], check=True)
    (ROOT / 'TestResults').mkdir(exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix=args.tier + '-', dir=ROOT / 'TestResults'))
    print(output, flush=True)
    destinations = {'macos': 'platform=macOS'}
    success = True
    for (platform, scheme, batch), tests in groups.items():
        if platform not in destinations:
            destinations[platform] = 'platform=iOS Simulator,id=' + simulator()
        project = Path(PROJECTS[scheme][0]) / ('Cog.xcodeproj' if scheme == 'CogApp' else scheme + '.xcodeproj')
        results = output / f'{platform}-{batch}'
        results.mkdir(exist_ok=True)
        success &= run_tests(project, scheme, destinations[platform], tests, results)
    if not args.only and args.platform != 'ios' and args.tier in ('fast', 'hardware'):
        flags = ['--math-only'] if args.tier == 'fast' else []
        success &= subprocess.call(['zsh', 'Scripts/test-terrain.sh', *flags]) == 0
    sys.exit(0 if success else 1)


if __name__ == '__main__':
    main()
