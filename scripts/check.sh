#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
mkdir -p "$ROOT/.tmp/codex"
WORK="$(mktemp -d "$ROOT/.tmp/codex/verify.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
xcrun swiftc -O -whole-module-optimization -warnings-as-errors -swift-version 5 -parse-as-library \
    Sources/Core.swift Sources/AmbientCore.swift Sources/MediaProtection.swift Sources/PlaybackRecovery.swift Sources/Typography.swift Sources/UpdateConfiguration.swift scripts/verify.swift \
    -framework AppKit -framework SwiftUI -framework CoreAudio -framework IOKit -o "$WORK/verify"
"$WORK/verify"
xcrun swiftc -O -whole-module-optimization -warnings-as-errors -swift-version 5 -parse-as-library \
    Sources/NotchLayout.swift Sources/NotchTimerState.swift Sources/NotchAgendaDates.swift scripts/verify-notch.swift -o "$WORK/verify-notch"
"$WORK/verify-notch"
xcrun swiftc -O -whole-module-optimization -warnings-as-errors -swift-version 5 -parse-as-library \
    -target arm64-apple-macos26.0 Sources/NotchLayout.swift Sources/NotchPresentation.swift Sources/NotchSurfaceUI.swift \
    scripts/verify-notch-presentation.swift -framework AppKit -framework SwiftUI -framework ColorSync -o "$WORK/verify-notch-presentation"
"$WORK/verify-notch-presentation"
xcrun swiftc -O -whole-module-optimization -warnings-as-errors -swift-version 5 -parse-as-library \
    Sources/NotchInteraction.swift scripts/verify-notch-interaction.swift -o "$WORK/verify-notch-input"
"$WORK/verify-notch-input"
xcrun swiftc -O -whole-module-optimization -warnings-as-errors -swift-version 5 -parse-as-library \
    Sources/PlaybackSelection.swift Sources/NotchLayout.swift Sources/NotchHoverGeometry.swift scripts/verify-player-hover.swift -o "$WORK/verify-player-hover"
"$WORK/verify-player-hover"
xcrun swiftc -O -whole-module-optimization -warnings-as-errors -swift-version 5 -parse-as-library \
    Sources/SystemMediaCore.swift Sources/SystemMediaBridge.swift Sources/PlaybackSelection.swift scripts/verify-system-media.swift -o "$WORK/verify-system-media"
"$WORK/verify-system-media"
WIDGET=(-import-objc-header Sources/WidgetShared/WidgetMemory.h Sources/WidgetShared/WidgetMemory.swift Sources/WidgetShared/WidgetSnapshot.swift)
xcrun swiftc -O -whole-module-optimization -warnings-as-errors -swift-version 5 -parse-as-library \
    "${WIDGET[@]}" Sources/WidgetShared/WidgetRoute.swift scripts/verify-widgetkit.swift -o "$WORK/verify-widgetkit"
"$WORK/verify-widgetkit"
xcrun swiftc -O -whole-module-optimization -warnings-as-errors -swift-version 5 -parse-as-library \
    "${WIDGET[@]}" Sources/WidgetExtensionRecovery.swift scripts/verify-widget-recovery.swift -o "$WORK/verify-widget-recovery"
"$WORK/verify-widget-recovery"
xcrun swiftc -O -whole-module-optimization -warnings-as-errors -swift-version 5 -parse-as-library \
    Sources/CodexUsage.swift Sources/CodexUsageBridge.swift Sources/CursorUsage.swift \
    scripts/verify-codex-usage.swift -o "$WORK/verify-codex-usage"
"$WORK/verify-codex-usage" "$WORK"
python3 - <<'PY'
import pathlib
import plistlib
import subprocess
info = plistlib.loads(pathlib.Path('Resources/Info.plist').read_bytes())
entitlements = plistlib.loads(pathlib.Path('Resources/Entitlements.plist').read_bytes())
if not info.get('NSCalendarsFullAccessUsageDescription', '').strip():
    raise SystemExit('Calendar access requires a visible purpose string.')
if entitlements.get('com.apple.security.personal-information.calendars') is not True:
    raise SystemExit('Calendar resource entitlement missing for hardened builds.')
license_text = pathlib.Path('LICENSE').read_text()
if not license_text.startswith('MIT License\n') or 'Copyright (c) 2026 KaizenTrick' not in license_text:
    raise SystemExit('MIT license or attribution missing.')
print('Calendar privacy and MIT attribution checks passed.')
latest = 'v0.15.0-b1794898038'
for candidate, allowed in [
    (latest, True),
    ('v0.15.0-b1794898039', True),
    ('v0.16.0-b1794898039', True),
    ('v0.14.1-b1794898039', False),
    ('v0.16.0-b1794898038', False),
    ('v0.16.0-b1794898037', False),
]:
    result = subprocess.run(['python3', 'scripts/appcast.py', '--check-release-order', latest, candidate],
                            capture_output=True)
    assert (result.returncode == 0) == allowed, (candidate, result.stderr)
print('Release ordering checks passed.')
PY
for script in scripts/*.sh; do bash -n "$script"; done
python3 scripts/audit-source.py
