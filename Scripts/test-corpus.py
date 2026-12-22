#!/usr/bin/env python3
"""Stage only verified public fixtures in the simulator test bundle's resource folder."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

CORPUS = Path(__file__).resolve().parents[1] / 'iOS/CogPluginsTests/Corpus'


def valid(path, item):
    if not path.is_file() or path.stat().st_size != item['bytes']:
        return False
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(65536), b''):
            digest.update(block)
    return digest.hexdigest() == item['sha256']


def stage(folder):
    for name, item in json.loads((folder / 'manifest.json').read_text()).items():
        digest = item['sha256']
        if not re.fullmatch('[a-f0-9]{64}', digest) or not re.fullmatch(r'[\w-]+[.][\w-]+', name):
            raise ValueError(f'Invalid corpus entry: {name}')
        path = folder / name
        if valid(path, item):
            continue
        url = f'https://assets.losno.co/cog/test-corpus/{digest}/{name}'
        print(f'Fetching {url}', flush=True)
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            download = Path(tmp) / name
            subprocess.run(['curl', '--fail', '--silent', '--show-error', '--retry', '2',
                            '--max-time', '120', '--output', str(download), url], check=True)
            if not valid(download, item):
                raise ValueError(f'Incorrect size or SHA-256 for {url}')
            download.replace(path)


if __name__ == '__main__':
    stage(CORPUS)
