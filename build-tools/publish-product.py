"""Publish a complete verified product set and advertise it under catalog.products.

Meyor 0.5.0+ installs these without a code change. Requires all three platforms.
"""
import base64, hashlib, json, os, pathlib, re, subprocess, sys, urllib.request
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from product_patch import make_patch
ROOT = pathlib.Path('downloads')
REPO = 'Azizbek-dsgn/Meyor-Releases'
PRODUCT, VERSION = os.environ['PRODUCT'], os.environ['PRODUCT_VERSION']
BUILT_IN = {'uzscribe', 'uzscribe-desktop', 'tempo', 'meyor', 'log', 'github', 'donate'}
EXT = {'mac-arm64': ('.dmg', '.zip'), 'mac-x64': ('.dmg', '.zip'), 'win-x64': ('.zip', '.exe')}

def gh(*args):
    return subprocess.check_output(['gh', *args], text=True, encoding='utf-8')

def api(endpoint):
    return json.loads(gh('api', endpoint))

# Tempass is built-in in Hustler (catalog.tempo) but builds through this generic workflow.
assert re.fullmatch(r'[a-z0-9][a-z0-9-]{1,40}', PRODUCT) and (PRODUCT not in BUILT_IN or PRODUCT == 'tempo')
assert re.fullmatch(r'\d+\.\d+\.\d+', VERSION)
revisions = {(ROOT / p / 'SOURCE_REVISION').read_text().strip() for p in EXT}
if len(revisions) != 1:
    raise RuntimeError('Platformalar turli commitdan yig‘ilgan.')
REVISION = revisions.pop()
assert re.fullmatch(r'[0-9a-f]{40}', REVISION)
meta = json.loads((ROOT / 'mac-arm64' / 'meyor.json').read_text(encoding='utf-8'))
assert meta['id'] == PRODUCT

def check_meta(m):
    """Same rules as Meyor's products.cjs, so a bad entry never reaches the catalog."""
    if not isinstance(m.get('name'), str) or not m['name'].strip() or len(m['name']) > 60:
        raise SystemExit('meyor.json: name noto‘g‘ri (1–60 belgi).')
    for field in ('detail', 'note', 'host'):
        if field in m and (not isinstance(m[field], str) or len(m[field]) > 400):
            raise SystemExit(f'meyor.json: {field} 400 belgidan oshmasin.')
    mac, win = m.get('mac') or {}, m.get('win') or {}
    if not re.fullmatch(r'\w[\w .-]{0,60}\.app', mac.get('app', '')) or not re.fullmatch(r'[A-Za-z0-9-]+(\.[A-Za-z0-9-]+){2,}', mac.get('bundleId', '')):
        raise SystemExit('meyor.json: mac.app / mac.bundleId noto‘g‘ri.')
    previous = mac.get('previous', [])
    if not isinstance(previous, list) or len(previous) > 3 or any(not isinstance(n, str) or not re.fullmatch(r'\w[\w .-]{0,60}\.app', n) or n == mac['app'] for n in previous):
        raise SystemExit('meyor.json: mac.previous noto‘g‘ri (eski .app nomlari, ko‘pi bilan 3 ta).')
    if not re.fullmatch(r'\w[\w .-]{0,60}\.exe', win.get('exe', ''), re.IGNORECASE):
        raise SystemExit('meyor.json: win.exe noto‘g‘ri.')
    if 'data' in m and (not isinstance(m['data'], str) or not re.fullmatch(r'[A-Za-z][A-Za-z0-9 ._-]{1,40}', m['data'])
                        or re.fullmatch(r'(?i)meyor|uzbeksubtitles|adobe|apple|microsoft|google|library|application support|appdata|local|roaming|programs|documents|desktop|downloads|system|windows', m['data'].strip())):
        raise SystemExit('meyor.json: data papka nomi noto‘g‘ri.')
    args = win.get('args', [])
    if not isinstance(args, list) or len(args) > 8 or any(not isinstance(a, str) or len(a) > 80 for a in args):
        raise SystemExit('meyor.json: win.args noto‘g‘ri.')

check_meta(meta)

tag = f'{PRODUCT}-v{VERSION}-{REVISION[:7]}'
old = api(f'repos/{REPO}/contents/catalog.json')
catalog = json.loads(base64.b64decode(old['content']))
previous = (catalog.get('products') or {}).get(PRODUCT) if PRODUCT != 'tempo' else None
PATCHES = pathlib.Path('patches'); PATCHES.mkdir(exist_ok=True)

def build_patch(platform, package):
    """Delta from the version in the catalog now; best-effort: any problem means no patch (full package only)."""
    try:
        prev = (previous or {}).get('assets', {}).get(platform)
        prev_version = (previous or {}).get('version')
        if not prev or not prev_version or prev_version == VERSION or not prev['url'].endswith('.zip') or package.suffix.lower() != '.zip':
            return None
        base = PATCHES / f'base-{platform}.zip'
        with urllib.request.urlopen(prev['url'], timeout=600) as r, open(base, 'wb') as f:
            while chunk := r.read(1 << 20):
                f.write(chunk)
        if hashlib.sha256(base.read_bytes()).hexdigest() != prev['sha256']:
            raise RuntimeError('oldingi paket xeshi mos emas')
        out = PATCHES / f'{PRODUCT}-{VERSION}-{platform}-patch-from-{prev_version}.zip'
        st = make_patch(base, package, out, old_version=prev_version, new_version=VERSION,
                        win_exe=(meta.get('win') or {}).get('exe') if platform.startswith('win') else None)
        base.unlink()
        if not st:
            return None
        print(f"{platform}: patch {prev_version} -> {VERSION}: {st['bytes']} bayt, {st['changed']} fayl o‘zgargan")
        data = out.read_bytes()
        return out, {'url': f'https://github.com/{REPO}/releases/download/{tag}/{out.name}', 'bytes': len(data),
                     'sha256': hashlib.sha256(data).hexdigest(), 'from': prev_version}
    except Exception as e:  # noqa: BLE001 - a patch is optional
        print(f'{platform}: patch yasalmadi ({e}); faqat to‘liq paket.')
        return None

assets, files = {}, []
for platform, allowed in EXT.items():
    found = [f for f in (ROOT / platform).iterdir() if f.name.startswith(f'{PRODUCT}-{VERSION}-{platform}') and f.suffix.lower() in allowed]
    if len(found) != 1:
        raise RuntimeError(f'{platform}: bitta paket kutilgan.')
    data = found[0].read_bytes()
    assets[platform] = {'url': f'https://github.com/{REPO}/releases/download/{tag}/{found[0].name}',
                        'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest()}
    files.append(str(found[0]))
    patch = build_patch(platform, found[0])
    if patch:
        files.append(str(patch[0]))
        assets[platform]['patch'] = patch[1]
existing = json.loads(gh('release', 'list', '--repo', REPO, '--limit', '100', '--json', 'tagName'))
if tag not in [r['tagName'] for r in existing]:
    gh('release', 'create', tag, '--repo', REPO, '--draft', '--title', f"{meta['name']} {VERSION}",
       '--notes', f"Compiled packages for Windows x64, Intel Mac and Apple Silicon Mac. Install with Hustler. Unsigned distribution.")
    gh('release', 'upload', tag, '--repo', REPO, *files)
release_id = json.loads(gh('release', 'view', tag, '--repo', REPO, '--json', 'databaseId'))['databaseId']
published = {a['name']: a for a in api(f'repos/{REPO}/releases/{release_id}')['assets']}
for asset in [a for x in assets.values() for a in (x, x.get('patch')) if a]:
    info = published[pathlib.PurePosixPath(asset['url']).name]
    if info['size'] != asset['bytes'] or info.get('digest') != 'sha256:' + asset['sha256']:
        raise RuntimeError('Release asset integrity mismatch')
gh('release', 'edit', tag, '--repo', REPO, '--draft=false', '--latest=false')

entry = {k: meta[k] for k in ('name', 'detail', 'note', 'host', 'mac', 'win', 'data') if k in meta}
entry.update(version=VERSION, revision=REVISION, channel=meta.get('channel', 'beta'), assets=assets)
if PRODUCT == 'tempo':
    catalog['tempo'] = {'version': VERSION, 'revision': REVISION, 'channel': 'beta', 'assets': assets}
else:
    catalog.setdefault('products', {})[PRODUCT] = entry
request = {'message': f"Publish {meta['name']} {VERSION}", 'sha': old['sha'],
           'content': base64.b64encode((json.dumps(catalog, indent=2, ensure_ascii=False) + '\n').encode()).decode()}
pathlib.Path('catalog-request.json').write_text(json.dumps(request), encoding='utf-8')
gh('api', f'repos/{REPO}/contents/catalog.json', '--method', 'PUT', '--input', 'catalog-request.json')
print(f"{meta['name']} {VERSION} published; Meyor shows it on the next check.")
