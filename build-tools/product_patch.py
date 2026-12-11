"""Delta packages for catalog products: only the files that changed since the previous release.

A patch is a zip holding the changed entries of the new package plus `.meyor-patch.json`:
  {"from": old version, "to": new version, "delete": [names], "files": {name: [size, crc32, is_link]}}
`files` describes every file of the finished app, so Hustler can verify the result before using it.
Hustler applies a patch only when the installed version equals `from`; otherwise it downloads the full package.
"""
import json, re, stat, zipfile

MANIFEST = '.meyor-patch.json'
# Windows: electron-builder stamps the version into the main exe, so it differs on every release even when the
# Electron runtime is the same. When no other runtime binary changed, the old exe is kept (app.getVersion()
# comes from app.asar; Hustler reads the version from its receipt on Windows).
RUNTIME = re.compile(r'\.(dll|pak|bin|dat|node|exe)$', re.IGNORECASE)


def _files(z):
    out = {}
    for i in z.infolist():
        if i.is_dir():
            continue
        is_link = stat.S_ISLNK(i.external_attr >> 16)
        out[i.filename] = (i.file_size, i.CRC, is_link, i)
    return out


def make_patch(old_zip, new_zip, out_zip, *, old_version, new_version, win_exe=None, max_ratio=0.6, full_bytes=None):
    """Writes out_zip and returns its stats, or None when a patch would not help (or cannot be safe)."""
    with zipfile.ZipFile(old_zip) as zo, zipfile.ZipFile(new_zip) as zn:
        old, new = _files(zo), _files(zn)
        if MANIFEST in new:
            return None
        changed = [n for n, v in new.items() if n not in old or old[n][:3] != v[:3]]
        deleted = sorted(n for n in old if n not in new)
        kept = []
        if win_exe:
            exe = [n for n in changed if n.lower() == win_exe.lower() or n.lower().endswith('/' + win_exe.lower())]
            others = [n for n in changed if RUNTIME.search(n) and n not in exe]
            if exe and not others and all(n in old for n in exe):
                kept = exe
                changed = [n for n in changed if n not in exe]
        if not changed and not deleted:
            return None
        files = {n: list(v[:3]) for n, v in new.items()}
        for n in kept:
            files[n] = list(old[n][:3])
        manifest = {'from': old_version, 'to': new_version, 'delete': deleted, 'files': files}
        with zipfile.ZipFile(out_zip, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as zp:
            for n in sorted(changed):
                info = new[n][3]
                copy = zipfile.ZipInfo(info.filename, date_time=info.date_time)
                copy.external_attr = info.external_attr
                copy.create_system = info.create_system
                copy.compress_type = zipfile.ZIP_STORED if new[n][2] else zipfile.ZIP_DEFLATED
                zp.writestr(copy, zn.read(info))
            zp.writestr(MANIFEST, json.dumps(manifest, separators=(',', ':')))
    import os
    size = os.path.getsize(out_zip)
    full = full_bytes or os.path.getsize(new_zip)
    if size > full * max_ratio:
        os.remove(out_zip)
        return None
    return {'bytes': size, 'changed': len(changed), 'deleted': len(deleted), 'kept': kept}
