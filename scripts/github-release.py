"""Stage verified Ballast files in a private GitHub release before publishing."""

import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import time


UPLOAD_TIMEOUT = 300


class RequestFailed(Exception):
    pass


def api(label, endpoint, *args, payload=None, timeout=45, recover=None, attempts=1):
    if payload is not None:
        args += ('--input', '-')
    for attempt in range(1, attempts + 1):
        print(f'› {label} (attempt {attempt}/{attempts}, timeout {timeout}s)', flush=True)
        start = time.monotonic()
        try:
            result = subprocess.run(
                ['gh', 'api', endpoint, *args], capture_output=True, text=True,
                input=json.dumps(payload) if payload is not None else None, timeout=timeout,
            )
        except subprocess.TimeoutExpired:
            message = 'timed out'
            transient = True
        else:
            if result.returncode == 0:
                print(f'  Done in {time.monotonic() - start:.1f}s', flush=True)
                return result.stdout
            message = result.stderr.strip() or f'gh exited {result.returncode}'
            transient = re.search(r'HTTP (408|429|5\d\d)|timed? ?out|connection reset|unexpected EOF|TLS handshake timeout', message, re.I)
        print(f'  {label} failed after {time.monotonic() - start:.1f}s: {message}', file=sys.stderr)
        if not transient or attempt == attempts:
            raise RequestFailed(label)
        time.sleep(attempt)
        if recover and recover():
            return


def listing(label, endpoint):
    pages = json.loads(api(label, endpoint, '--paginate', '--slurp', attempts=3))
    return [item for page in pages for item in page]


def fingerprint(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return path.name, 'uploaded', path.stat().st_size, 'sha256:' + digest.hexdigest()


def publish(repo, tag, revision, title, notes, rc, *files):
    releases = f'repos/{repo}/releases'
    for release in listing(f'Checking for incomplete drafts of {tag}', releases + '?per_page=100'):
        if release['draft'] and release['tag_name'] == tag:
            api(f"Removing incomplete draft {release['id']}", f"{releases}/{release['id']}", '-X', 'DELETE')

    draft = json.loads(api(f'Creating private GitHub draft for {tag}', releases, payload={
        'tag_name': tag, 'target_commitish': revision, 'name': title, 'body': notes, 'draft': True,
    }))
    release = f"{releases}/{int(draft['id'])}"
    assets = release + '/assets'

    def recover_upload():
        # A lost response can mean GitHub stored the file, or left a starter asset.
        for asset in listing(f'Checking whether GitHub received {path.name}', assets):
            if asset['name'] == path.name:
                if asset['state'] == 'uploaded':
                    return True  # The final comparison still checks its size and digest.
                if asset['state'] == 'starter':
                    api(f'Removing partial {path.name}', f"{releases}/assets/{asset['id']}", '-X', 'DELETE')
        return False

    paths = list(map(Path, files))
    for path in paths:
        mime = 'application/xml' if path.suffix == '.xml' else 'application/octet-stream'
        api(f'Uploading {path.name}', f'https://uploads.github.com/{assets}?name={path.name}',
            '--input', str(path), '-H', f'Content-Type: {mime}', timeout=UPLOAD_TIMEOUT,
            recover=recover_upload, attempts=3)

    uploaded = listing('Checking uploaded file sizes and SHA-256 hashes', assets)
    actual = sorted((a['name'], a['state'], a['size'], a.get('digest')) for a in uploaded)
    if actual != sorted(map(fingerprint, paths)):
        raise SystemExit(f'ERROR: The {tag} draft does not hold the verified files. It stays private.')

    try:
        api(f'Publishing {tag} on GitHub', release, '-X', 'PATCH', payload={
            'draft': False, 'prerelease': rc == 'yes', 'make_latest': 'false' if rc == 'yes' else 'true',
        })
    except RequestFailed:
        raise SystemExit(f'ERROR: Check {tag} on GitHub before retrying. Publication status is unknown.')


if __name__ == '__main__':
    try:
        publish(*sys.argv[1:])
    except RequestFailed:
        raise SystemExit(f'ERROR: Uploading {sys.argv[2]} stopped. No public release created. Retry without a version override.')
