#!/bin/bash
# Prints release notes for one extension, filled in from its manifest, its
# Info.plist, the disk image's checksum file and THIRD_PARTY_NOTICES.md.
# Known limitations come from Extensions/<Name>/known-limitations.md when present.
set -euo pipefail
DISTRIBUTION="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${EXTENSIONS_ROOT:-$DISTRIBUTION/..}" && pwd)"
if (( $# != 2 )); then echo "Usage: Distribution/release-notes.sh <Name> <path to .dmg>" >&2; exit 2; fi
NAME="$1"
DMG="$2"
[[ -f "$DMG.sha256" ]] || { echo "Missing $DMG.sha256" >&2; exit 1; }
exec python3 - "$ROOT" "$NAME" "$DMG" "$DISTRIBUTION/release-notes-template.md" <<'PY'
import json, pathlib, plistlib, re, sys
root, name, dmg, template = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(sys.argv[3]), pathlib.Path(sys.argv[4])
source = root / "Extensions" / name
manifest = json.loads((source / "manifest.json").read_text())
info = plistlib.loads((source / "Resources" / "Info.plist").read_bytes())

descriptions = {
    "camera": "**Camera.** {name} asks for it in its own name the first time you start something that needs it.",
    "systemAudioCapture": "**System audio recording.** {name} asks for it in its own name the first time "
                          "you turn on live music bars. Sound is turned into bar heights on your Mac; nothing is recorded or saved.",
}
permissions = [descriptions.get(p, f"**{p}**").format(name=manifest["name"]) for p in manifest["permissions"]]

notices = ""
third_party = root / "THIRD_PARTY_NOTICES.md"
if third_party.is_file():
    match = re.search(rf"^## {re.escape(manifest['name'])}\n(.*?)(?=^## |\Z)", third_party.read_text(), re.MULTILINE | re.DOTALL)
    notices = match.group(1).strip() if match else ""
limitations_file = source / "known-limitations.md"
limitations = limitations_file.read_text().strip() if limitations_file.is_file() else ""
if manifest.get("experimental"):
    limitations = "- This extension is experimental.\n" + limitations

minimum_host = manifest.get("minimumHostVersion")
if not minimum_host:
    # The notes must say which Notchako the extension needs.
    sys.exit(f"{name}/manifest.json sets no minimumHostVersion.")
values = {
    "NAME": manifest["name"],
    "VERSION": manifest["version"],
    "SUMMARY": manifest.get("summary", ""),
    "DMG": dmg.name,
    "MINIMUM_MACOS": info.get("LSMinimumSystemVersion", "15.0"),
    "MINIMUM_NOTCHAKO": f"{minimum_host} or later, with the Extensions page.",
    "PERMISSIONS": "\n".join(f"- {p}" for p in permissions) or "- None.",
    "CHECKSUM": pathlib.Path(f"{dmg}.sha256").read_text().strip(),
    "NOTICES": notices or "It contains no third-party code.",
    "LIMITATIONS": limitations.strip() or "- None recorded for this release.",
}
text = template.read_text()
for key, value in values.items():
    text = text.replace("{{" + key + "}}", value)
leftover = re.findall(r"\{\{[A-Z_]+\}\}", text)
if leftover:
    sys.exit(f"Unfilled fields: {', '.join(leftover)}")
print(text, end="")
PY
