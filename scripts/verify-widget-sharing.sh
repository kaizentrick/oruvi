#!/bin/bash
set -euo pipefail
ROOT="${TMPDIR:-/tmp}/.tmp/codex"
mkdir -p "$ROOT"
WORK="$(mktemp -d "$ROOT/widget-ipc.XXXXXX")"; export WORK
trap 'rm -rf -- "$WORK"' EXIT
xcrun swiftc -O -warnings-as-errors -swift-version 5 -parse-as-library \
    -import-objc-header Sources/WidgetShared/WidgetMemory.h Sources/WidgetShared/WidgetMemory.swift \
    Sources/WidgetShared/WidgetSnapshot.swift scripts/verify-widget-store-process.swift -o "$WORK/Probe"
python3 - <<'PY'
import os, pathlib, plistlib, shutil, subprocess, uuid
root = pathlib.Path(os.environ['WORK'])
group = 'group.oruvi.' + uuid.uuid4().hex[:15]
apps = {}
for name in ['Host', 'Reader']:
    app = root/(name+'.app'); (app/'Contents/MacOS').mkdir(parents=True)
    shutil.copy(root/'Probe',app/'Contents/MacOS/Probe')
    info = {'CFBundleIdentifier':'com.kaizentrick.Oruvi.CI.'+name,'CFBundleName':name,'CFBundleExecutable':'Probe','CFBundlePackageType':'APPL','CFBundleVersion':'1','OruviWidgetAppGroup':group}
    (app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
    ent = {'com.apple.security.application-groups':[group]}
    if name == 'Reader': ent['com.apple.security.app-sandbox'] = True
    path = root/(name+'.plist'); path.write_bytes(plistlib.dumps(ent))
    subprocess.run(['codesign','--force','--sign','-','--entitlements',str(path),str(app)],check=True)
    apps[name] = str(app/'Contents/MacOS/Probe')
try:
    subprocess.run([apps['Host'],'write'],check=True,timeout=15)
    subprocess.run([apps['Reader'],'read'],check=True,timeout=15)
finally:
    subprocess.run([apps['Host'],'clear'],check=True,timeout=15)
subprocess.run([apps['Reader'],'empty'],check=True,timeout=15)
print('PASS: community IPC in a sandboxed reader, including cleanup.')
PY
