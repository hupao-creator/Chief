#!/bin/bash
set -euo pipefail

payload=$1
image=$2
writable="$(dirname "$payload")/volume.dmg"

# The signed app is already complete. Set the Finder flag on the volume root
# itself, since hdiutil create does not copy the source directory's root flags.
hdiutil create -volname 'Install Chief Alpha' -srcfolder "$payload" -fs HFS+ -format UDRW "$writable"
mountpoint=$(mktemp -d "${TMPDIR:-/tmp}/chief-alpha-volume.XXXXXXXX")
cleanup() {
    # Keep the mount outside the recursively cleaned packaging staging tree.
    # Even an interrupted attach may have mounted the volume before returning.
    if [[ "$(stat -f %d "$mountpoint")" != "$(stat -f %d "$(dirname "$mountpoint")")" ]]; then
        hdiutil detach "$mountpoint" || hdiutil detach -force "$mountpoint"
    fi
    rmdir "$mountpoint"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
hdiutil attach "$writable" -nobrowse -readwrite -mountpoint "$mountpoint"
xcrun SetFile -a C "$mountpoint"
hdiutil detach "$mountpoint"

hdiutil convert "$writable" -format UDZO -o "$image"
xcrun swift "$(dirname "$0")/set-dmg-icon.swift" "$payload/.VolumeIcon.icns" "$image"
