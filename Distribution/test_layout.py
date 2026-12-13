"""Repository layout checks. Standard library only; no network, signing or app launch.

    python3 Distribution/test_layout.py

Checks that need files a later change adds (an extension's Package.swift,
Info.plist or entitlements) are skipped with a message until those files exist.
"""
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Distribution"))
import extension_manifest  # noqa: E402

KIT = ROOT / "Packages" / "NotchakoExtensionKit"
EXTENSIONS = sorted(p for p in (ROOT / "Extensions").iterdir() if p.is_dir()) if (ROOT / "Extensions").is_dir() else []
WORKFLOWS = ROOT / ".github" / "workflows"

# Built from pieces so this file does not match its own patterns.
HOME_PATH = re.compile("(?<![A-Za-z0-9_.~-])/" + "(?:Users|home)/[A-Za-z0-9._-]+")
PRIVATE_MATERIAL = re.compile("-----BEGIN [A-Z ]*" + "(?:PRIVATE KEY|CERTIFICATE)-----")
# A real identity names a ten-character team; placeholders such as (TEAMID) do not.
SIGNING_IDENTITY = re.compile("(?:Developer ID Application|Apple Distribution|Apple Development)" + r": [^\n\"'<>$]+\([A-Z0-9]{10}\)")
BINARY_SUFFIXES = {".png", ".icns", ".jpg", ".jpeg", ".gif", ".wav", ".pdf", ".dmg", ".zip", ".a", ".dylib"}


def repository_files():
    """Tracked files plus new files that are not ignored."""
    result = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
                            cwd=ROOT, capture_output=True, text=True, check=True)
    return [ROOT / name for name in result.stdout.split("\0") if name and (ROOT / name).is_file()]


def text_of(path):
    if path.suffix.lower() in BINARY_SUFFIXES:
        return None
    data = path.read_bytes()
    if b"\0" in data[:8192]:
        return None
    return data.decode("utf-8", errors="replace")


def dump_package(package_dir):
    scratch = tempfile.mkdtemp(prefix="notchako-layout-")
    try:
        result = subprocess.run(["swift", "package", "--package-path", str(package_dir), "--scratch-path", scratch,
                                 "--disable-sandbox", "dump-package"],
                                capture_output=True, text=True, check=True)
        return json.loads(result.stdout)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def workflow_extension(text):
    match = re.search(r"^\s*EXTENSION:\s*([A-Za-z0-9]+)\s*$", text, re.MULTILINE)
    return match.group(1) if match else None


class PackageManifestTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swift"), "swift is not installed")
    def test_root_manifest_exposes_the_same_libraries_as_the_kit(self):
        root, kit = dump_package(ROOT), dump_package(KIT)

        def libraries(package):
            return {p["name"]: sorted(p["targets"]) for p in package["products"] if "library" in p["type"]}

        def library_targets(package):
            return {t["name"]: sorted(d["byName"][0] for d in t["dependencies"] if "byName" in d)
                    for t in package["targets"] if t["type"] == "regular"}

        self.assertEqual(libraries(root), libraries(kit))
        self.assertEqual(library_targets(root), library_targets(kit))
        for target in root["targets"]:
            self.assertTrue(target["path"].startswith("Packages/NotchakoExtensionKit/Sources/"),
                            f"{target['name']} must use the kit's sources, not a copy")
        self.assertEqual(root["platforms"], kit["platforms"])


class ExtensionFolderTests(unittest.TestCase):
    def test_there_are_extensions(self):
        self.assertTrue(EXTENSIONS, "Extensions/ has no extension folders")

    def test_every_extension_has_a_valid_manifest_with_a_unique_id(self):
        seen = {}
        for folder in EXTENSIONS:
            with self.subTest(extension=folder.name):
                path = folder / "manifest.json"
                self.assertTrue(path.is_file(), f"{folder.name} has no manifest.json")
                manifest = extension_manifest.load(path)
                self.assertEqual(extension_manifest.problems(manifest), [])
                self.assertNotIn(manifest["id"], seen, f"id also used by {seen.get(manifest['id'])}")
                seen[manifest["id"]] = folder.name

    def test_extension_names_are_plain(self):
        for folder in EXTENSIONS:
            self.assertRegex(folder.name, r"^[A-Za-z][A-Za-z0-9]*$")

    def test_package_has_an_executable_product_named_after_the_folder(self):
        for folder in EXTENSIONS:
            with self.subTest(extension=folder.name):
                if not (folder / "Package.swift").is_file():
                    self.skipTest(f"{folder.name}/Package.swift does not exist yet")
                if not shutil.which("swift"):
                    self.skipTest("swift is not installed")
                products = dump_package(folder)["products"]
                executables = [p["name"] for p in products if "executable" in p["type"]]
                if not executables:
                    self.skipTest(f"{folder.name} has no executable product yet")
                self.assertIn(folder.name, executables)

    def test_info_plist_agrees_with_the_manifest(self):
        for folder in EXTENSIONS:
            with self.subTest(extension=folder.name):
                path = folder / "Resources" / "Info.plist"
                if not path.is_file():
                    self.skipTest(f"{folder.name}/Resources/Info.plist does not exist yet")
                info = plistlib.loads(path.read_bytes())
                manifest = extension_manifest.load(folder / "manifest.json")
                self.assertEqual(info.get("CFBundleIdentifier"), manifest["id"])
                self.assertEqual(info.get("CFBundleShortVersionString"), manifest["version"])
                self.assertEqual(info.get("CFBundleExecutable"), folder.name)
                self.assertIs(info.get("LSUIElement"), True)

    def test_entitlements_leave_the_app_group_and_debug_keys_out(self):
        for folder in EXTENSIONS:
            with self.subTest(extension=folder.name):
                path = folder / "Resources" / f"{folder.name}.entitlements"
                if not path.is_file():
                    self.skipTest(f"{folder.name}/Resources/{folder.name}.entitlements does not exist yet")
                entitlements = plistlib.loads(path.read_bytes())
                # The app group is added at signing time from TEAM_ID.
                self.assertNotIn("com.apple.security.application-groups", entitlements)
                self.assertNotIn("com.apple.security.get-task-allow", entitlements)
                self.assertNotIn("com.apple.security.cs.disable-library-validation", entitlements)
                self.assertNotIn("com.apple.security.app-sandbox", entitlements)


class RepositoryHygieneTests(unittest.TestCase):
    def test_text_files_hold_no_home_paths_keys_certificates_or_identities(self):
        for path in repository_files():
            text = text_of(path)
            if text is None:
                continue
            name = path.relative_to(ROOT)
            with self.subTest(file=str(name)):
                self.assertIsNone(HOME_PATH.search(text), "absolute home-directory path")
                self.assertIsNone(PRIVATE_MATERIAL.search(text), "private key or certificate")
                self.assertIsNone(SIGNING_IDENTITY.search(text), "signing identity")

    def test_no_model_weights_or_signing_files_in_the_repository(self):
        forbidden = (".mlmodel", ".mlpackage", ".onnx", ".p12", ".p8", ".cer", ".mobileprovision", ".provisionprofile")
        for path in repository_files():
            parts = {part.lower() for part in path.relative_to(ROOT).parts}
            self.assertFalse(path.name.lower().endswith(forbidden) or any(p.endswith(".mlmodelc") for p in parts),
                             str(path.relative_to(ROOT)))

    def test_shell_scripts_parse(self):
        for path in repository_files():
            if path.suffix == ".sh":
                with self.subTest(script=str(path.relative_to(ROOT))):
                    result = subprocess.run(["bash", "-n", str(path)], capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)


class WorkflowTests(unittest.TestCase):
    def workflows(self):
        if not WORKFLOWS.is_dir():
            self.skipTest(".github/workflows does not exist")
        return {path: path.read_text() for path in sorted(WORKFLOWS.glob("*.yml"))}

    def test_every_extension_has_its_own_workflow(self):
        owners = {workflow_extension(text) for text in self.workflows().values()}
        for folder in EXTENSIONS:
            self.assertIn(folder.name, owners, f"no workflow sets EXTENSION: {folder.name}")

    def test_each_workflow_names_its_own_extension_only(self):
        names = [folder.name for folder in EXTENSIONS]
        workflows = self.workflows()
        tag_prefixes = {}
        for text in workflows.values():
            owner = workflow_extension(text)
            match = re.search(r"^\s*TAG_PREFIX:\s*(\S+)\s*$", text, re.MULTILINE)
            if owner and match:
                tag_prefixes[owner] = match.group(1)
        for path, text in workflows.items():
            owner = workflow_extension(text)
            with self.subTest(workflow=path.name):
                for other in names:
                    if other == owner:
                        continue
                    self.assertNotIn(other, text, f"{path.name} mentions {other}")
                    if other in tag_prefixes:
                        self.assertNotIn(tag_prefixes[other], text, f"{path.name} uses {other}'s tag")

    def test_permissions_default_to_read_and_releases_stay_drafts(self):
        for path, text in self.workflows().items():
            with self.subTest(workflow=path.name):
                self.assertRegex(text, r"(?m)^permissions:\n\s+contents: read\s*$")
                self.assertNotIn("pull_request_target", text)
                for line in text.splitlines():
                    if "gh release create" in line:
                        self.assertIn("--draft", line)
                    if "gh release edit" in line:
                        self.assertNotIn("--draft=false", line)
                    if re.match(r"\s*runs-on:", line):
                        self.assertIn("macos-15", line)
                    if re.match(r"\s*-?\s*uses:", line):
                        self.assertRegex(line, r"@v\d+\s*$", "actions are pinned to a major version")

    def test_extension_workflows_build_only_their_own_extension(self):
        for path, text in self.workflows().items():
            owner = workflow_extension(text)
            if not owner:
                continue
            with self.subTest(workflow=path.name):
                self.assertIn(f"Extensions/{owner}/**", text)
                self.assertIn("Packages/**", text)
                for line in text.splitlines():
                    for script in ("build-extension.sh", "package-dmg.sh"):
                        if script in line and not line.strip().startswith("#"):
                            self.assertIn('"$EXTENSION"', line)


if __name__ == "__main__":
    unittest.main(verbosity=2)
