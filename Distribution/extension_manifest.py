"""Reads and checks an extension's manifest.json. Standard library only.

The rules follow ExtensionManifest.validate() in NotchakoExtensionKit, so a
manifest that passes here also decodes in Notchako. The scripts in this folder
use it from the command line:

    python3 Distribution/extension_manifest.py check <manifest.json>
    python3 Distribution/extension_manifest.py field <manifest.json> <key>
"""
import json
import re
import sys

REQUIRED = {
    "id": str,
    "name": str,
    "version": str,
    "apiVersion": int,
    "publisher": str,
    "executionMode": str,
    "capabilities": list,
    "permissions": list,
    "experimental": bool,
}
OPTIONAL = {"summary": str, "minimumHostVersion": str}
EXECUTION_MODES = {"onDemand", "persistent"}
MAXIMUM_BYTES = 16 * 1024

VERSION = re.compile(r"^[0-9]{1,6}(\.[0-9]{1,6}){0,2}$")
LABEL = re.compile(r"^[A-Za-z0-9-]+$")
TOKEN = re.compile(r"^[A-Za-z0-9._-]{1,64}$")


def is_identifier(text):
    if not isinstance(text, str) or not 3 <= len(text.encode()) <= 128:
        return False
    labels = text.split(".")
    return len(labels) >= 2 and all(LABEL.match(label) for label in labels)


def is_display_text(text, maximum):
    if not isinstance(text, str) or not text.strip() or len(text) > maximum:
        return False
    return not any(ord(c) < 0x20 or 0x7F <= ord(c) < 0xA0 for c in text)


def problems(manifest):
    """Returns a list of readable problems; empty when the manifest is valid."""
    if not isinstance(manifest, dict):
        return ["the manifest must be a JSON object"]
    found = []
    for key, kind in REQUIRED.items():
        if key not in manifest:
            found.append(f"missing key: {key}")
        # bool is a subclass of int; apiVersion must be a real number.
        elif not isinstance(manifest[key], kind) or (kind is int and isinstance(manifest[key], bool)):
            found.append(f"{key} must be {kind.__name__}")
    for key, kind in OPTIONAL.items():
        if key in manifest and not isinstance(manifest[key], kind):
            found.append(f"{key} must be {kind.__name__}")
    if found:
        return found
    if not is_identifier(manifest["id"]):
        found.append("id must be a reverse-DNS identifier")
    if not VERSION.match(manifest["version"]):
        found.append("version must be major.minor.patch")
    if not 1 <= manifest["apiVersion"] <= 1000:
        found.append("apiVersion is out of range")
    if manifest["executionMode"] not in EXECUTION_MODES:
        found.append("executionMode must be onDemand or persistent")
    for key in ("name", "publisher"):
        if not is_display_text(manifest[key], 64):
            found.append(f"{key} must be 1 to 64 printable characters")
    for key in ("capabilities", "permissions"):
        values = manifest[key]
        if len(values) > 16 or len(set(map(str, values))) != len(values) \
                or not all(isinstance(v, str) and TOKEN.match(v) for v in values):
            found.append(f"{key} must be up to 16 unique tokens")
    if "summary" in manifest and not is_display_text(manifest["summary"], 200):
        found.append("summary must be 1 to 200 printable characters")
    if "minimumHostVersion" in manifest and not VERSION.match(manifest["minimumHostVersion"]):
        found.append("minimumHostVersion must be major.minor.patch")
    return found


def load(path):
    with open(path, "rb") as handle:
        data = handle.read(MAXIMUM_BYTES + 1)
    if len(data) > MAXIMUM_BYTES:
        raise ValueError(f"{path} is larger than {MAXIMUM_BYTES} bytes")
    return json.loads(data)


def main(arguments):
    if len(arguments) == 2 and arguments[0] == "check":
        try:
            found = problems(load(arguments[1]))
        except (OSError, ValueError) as error:
            found = [str(error)]
        for problem in found:
            print(f"{arguments[1]}: {problem}", file=sys.stderr)
        return 1 if found else 0
    if len(arguments) == 3 and arguments[0] == "field":
        value = load(arguments[1]).get(arguments[2])
        if value is None:
            return 1
        print(json.dumps(value) if isinstance(value, (list, dict, bool)) else value)
        return 0
    print("Usage: extension_manifest.py check <manifest> | field <manifest> <key>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
