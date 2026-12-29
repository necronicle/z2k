"""Ephemeral signed releases. Never reads the owner's private signing key."""
import hashlib
import json
import pathlib
import shutil
import subprocess
import sys

repo = pathlib.Path(__file__).resolve().parents[2]
dest = pathlib.Path(sys.argv[1])
arch = sys.argv[2]
pub = dest / 'files/etc/z2k-update-pub.pem'
private = dest.parent / 'test.pem'
pub.parent.mkdir(parents=True, exist_ok=True)
if not private.exists():
    subprocess.run(['openssl', 'genpkey', '-algorithm', 'ED25519', '-out', private], check=True)
subprocess.run(['openssl', 'pkey', '-in', private, '-pubout', '-out', pub], check=True)
bootstrap = (repo/'z2k.sh').read_text().replace((repo/'files/etc/z2k-update-pub.pem').read_text().strip(), pub.read_text().strip())
(dest/'z2k.sh').write_text(bootstrap)
manifest = json.loads((repo/'UPDATES.json').read_text())
paths = set(manifest['files_sha256'])
paths.discard('files/lua/z2k-preflight.lua')
paths.update(('files/lua/z2k-youtube-ws.lua','files/z2k-rt-route.sh','files/lists/rt-domains.txt','files/fake/tls_clienthello_www_google_com_2.bin'))
paths.update(str(p.relative_to(repo)) for p in (repo/'lib/openwrt').glob('*.sh'))
paths.add('z2k-verify/builds/z2k-verify-linux-' + arch)
sums = {}
for name in sorted(paths):
    if '/builds/' in name and not name.endswith('-' + arch):
        continue
    out = dest/name
    if name not in ('files/etc/z2k-update-pub.pem', 'z2k.sh'):
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(repo/name, out)
    sums[name] = hashlib.sha256(out.read_bytes()).hexdigest()
def release(number, seq, overrides=None):
    # Exactly one history entry per line, like gen_file_hashes.sh and the panel.
    meta = dest / ('release%d' % number)
    meta.mkdir(exist_ok=True)
    updated = sums.copy()
    for name, content in (overrides or {}).items():
        path = meta / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        updated[name] = hashlib.sha256(content).hexdigest()
    history = [dict(v='p-900.' + str(i), type='patch', desc='OpenWrt fixture', ref='test',
                    ts='2026-12-26T00:00:00Z', files=[]) for i in range(1, seq + 1)]
    data = dict(schema=1, branch='z2k-enhanced', seq=seq, current=history[-1]['v'], files_sha256=updated)
    m = meta / 'UPDATES.json'
    m.write_text(json.dumps(data, indent=2)[:-2] + ',\n  "history": [\n' +
                 ',\n'.join(map(json.dumps, history)) + '\n  ]\n}\n')
    subprocess.run(['openssl', 'pkeyutl', '-sign', '-rawin', '-inkey', private, '-in', m,
                    '-out', meta/'UPDATES.json.sig'], check=True)


release(1, 1)
release(2, 2)
# Correctly signed, but fails validation after switching the tree.
release(3, 3, {'lib/openwrt/daemon.sh': b'#!/bin/sh\nexit 1\n'})
release(4, 4, {'quic_strats.ini': b'unmodified\n'})
(dest/'release4/quic_strats.ini').write_bytes(b'corrupt\n')
release(5, 5)
(dest/'release5/UPDATES.json.sig').write_bytes((dest/'release1/UPDATES.json.sig').read_bytes())
release(6, 2, {'quic_strats.ini': b'changed within the same release\n'})
