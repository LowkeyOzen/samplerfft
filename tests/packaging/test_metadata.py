"""Regression coverage for bundles that build successfully but cannot register."""

import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("metadata", ROOT / "scripts/check-macos-metadata.py")
metadata = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metadata)


class BundleMetadataTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.app = Path(self.temp.name) / "SamplerFFT.app"
        self.extension = self.app / "Contents/PlugIns/SamplerFFTAU.appex"
        for bundle, source, executable, identifier in (
            (self.app, "App-Info.plist", "SamplerFFT", "com.samplerfft.app"),
            (self.extension, "AU-Info.plist", "SamplerFFTAU", "com.samplerfft.app.au"),
        ):
            with (ROOT / "macos/Config" / source).open("rb") as stream:
                info = plistlib.load(stream)
            info["CFBundleExecutable"] = executable
            info["CFBundleIdentifier"] = identifier
            (bundle / "Contents/MacOS").mkdir(parents=True)
            (bundle / "Contents/MacOS" / executable).touch()
            with (bundle / "Contents/Info.plist").open("wb") as stream:
                plistlib.dump(info, stream)

    def change_extension(self, change):
        path = self.extension / "Contents/Info.plist"
        with path.open("rb") as stream:
            info = plistlib.load(stream)
        change(info)
        with path.open("wb") as stream:
            plistlib.dump(info, stream)

    def test_checked_in_component_is_valid(self):
        metadata.validate_bundle(self.app)

    def test_generated_plist_without_extension_is_rejected(self):
        self.change_extension(lambda info: info.pop("NSExtension"))
        with self.assertRaisesRegex(ValueError, "NSExtension metadata is missing"):
            metadata.validate_bundle(self.app)

    def test_mismatched_component_identity_is_rejected(self):
        self.change_extension(lambda info: info["NSExtension"]["NSExtensionAttributes"]["AudioComponents"][0].update(subtype="wrong"))
        with self.assertRaisesRegex(ValueError, "subtype"):
            metadata.validate_bundle(self.app)

    def test_missing_extension_executable_is_rejected(self):
        (self.extension / "Contents/MacOS/SamplerFFTAU").unlink()
        with self.assertRaisesRegex(ValueError, "executable is missing"):
            metadata.validate_bundle(self.app)


if __name__ == "__main__":
    unittest.main()
