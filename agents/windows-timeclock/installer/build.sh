#!/usr/bin/env bash
# Builds ICTAsyst-Timeclock-Setup-<version>.exe with NSIS (apt install nsis / choco install nsis).
#
#   ./build.sh 1.0.0 [path/to/activitywatch-v0.14.1-windows-x86_64-setup.exe]
#
# Settings (not secrets) can be overridden with environment variables:
#   LK_SERVER    https://erp.ictasyst.lk
#   LK_TENANT    Microsoft Entra tenant id
#   LK_CLIENTID  Entra app (client) id the agent signs in with
# Then upload the .exe in the ERP: LK Timeclock Release > New, tick Published. PCs update within 12 hours.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${1:?usage: build.sh <version> [activitywatch-setup.exe]}"
AW="${2:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must look like 1.2.0" >&2; exit 1; }
SERVER="${LK_SERVER:-https://erp.ictasyst.lk}"
TENANT="${LK_TENANT:-7203e234-536c-4b2a-a8b2-44f42e9cfe83}"
CLIENTID="${LK_CLIENTID:-957eaf27-0726-40b9-ad68-0b5a83f7c35a}"
mkdir -p dist build

# The staff notice as plain text for the agreement page (no markdown, no signature lines).
sed -e 's/\*\*//g' -e 's/^# //' -e '/^---$/,$d' ../STAFF-NOTICE.md | sed 's/$/\r/' > build/notice.txt

ARGS=(-V2 -DVERSION="$VERSION" -DSERVER="$SERVER" -DTENANT="$TENANT" -DCLIENTID="$CLIENTID"
	-DNOTICE="build/notice.txt" -DOUTFILE="dist/ICTAsyst-Timeclock-Setup-$VERSION.exe")
if [[ -n "$AW" ]]; then
	[[ -f "$AW" ]] || { echo "not found: $AW" >&2; exit 1; }
	ARGS+=(-DAWSETUP="$(realpath "$AW")")
else
	echo "warning: no ActivityWatch setup given; app and website time needs ActivityWatch installed separately" >&2
fi
makensis "${ARGS[@]}" timeclock.nsi
sha256sum "dist/ICTAsyst-Timeclock-Setup-$VERSION.exe"
