"""Check a published MacCad.zip without increasing the asset counter by default."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import time
from urllib.parse import quote

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('tag')
mode = parser.add_mutually_exclusive_group(required=True)
mode.add_argument('--local', type=Path, help='compare this ZIP to the published digest')
mode.add_argument('--download', type=Path, help='save a fresh verification copy and log the download')
args = parser.parse_args()
repo = 'repos/dshills/MacCad/releases'
data = json.loads(subprocess.check_output(['gh', 'api', repo + '/tags/' + quote(args.tag, safe='')]))
asset, = [a for a in data['assets'] if a['name'] == 'MacCad.zip']
if data['draft'] or asset['state'] != 'uploaded':
    parser.error('Expected a published release with a complete ZIP')
path = args.local or args.download
if args.download:
    common = subprocess.check_output(['git', 'rev-parse', '--git-common-dir'], text=True).strip()
    ledger = Path(common) / 'maccad-verification.jsonl'
    with ledger.open('a') as log, path.open('xb') as output:
        subprocess.run(['gh', 'api', repo + '/assets/' + str(asset['id']),
                        '-H', 'Accept: application/octet-stream'], stdout=output, check=True)
        if output.tell() != asset['size']:
            raise SystemExit('Incomplete download')
        print(json.dumps(dict(asset=asset['id'], tag=args.tag, timestamp=time.time())), file=log)
digest = hashlib.sha256()
with path.open('rb') as source:
    for chunk in iter(lambda: source.read(1024 * 1024), b''):
        digest.update(chunk)
if 'sha256:' + digest.hexdigest() != asset.get('digest'):
    raise SystemExit('Published SHA-256 missing or mismatched')
print(args.tag, 'MacCad.zip verified', digest.hexdigest())
