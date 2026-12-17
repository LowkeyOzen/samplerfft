#!/usr/bin/env python3
"""Fail before registration when AUv3 discovery metadata is missing or invalid."""

import argparse
from pathlib import Path
import plistlib
import sys


def validate_bundle(app: Path) -> None:
    extension = app / "Contents/PlugIns/SamplerFFTAU.appex"
    for bundle, package_type in ((app, "APPL"), (extension, "XPC!")):
        with (bundle / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        if info.get("CFBundlePackageType") != package_type:
            raise ValueError(f"{bundle}: incorrect bundle package type")
        executable = info.get("CFBundleExecutable", "")
        if not executable or not (bundle / "Contents/MacOS" / executable).is_file():
            raise ValueError(f"{bundle}: bundle executable is missing")
        if not info.get("CFBundleIdentifier"):
            raise ValueError(f"{bundle}: bundle identifier is missing")

    attributes = info.get("NSExtension", {})
    if attributes.get("NSExtensionPointIdentifier") != "com.apple.AudioUnit-UI":
        raise ValueError("AUv3 NSExtension metadata is missing; check INFOPLIST_FILE in project.yml")
    if attributes.get("NSExtensionPrincipalClass") != "SFFTAudioUnitViewController":
        raise ValueError("AUv3 factory principal class is missing or incorrect")
    components = attributes.get("NSExtensionAttributes", {}).get("AudioComponents", [])
    if len(components) != 1:
        raise ValueError("Expected exactly one AUv3 AudioComponents descriptor")
    component = components[0]
    for key, expected in {"type": "aufx", "subtype": "sfft", "manufacturer": "SFFT"}.items():
        if component.get(key) != expected:
            raise ValueError(f"Incorrect AudioComponents {key}: expected {expected}")
    if not component.get("name") or not isinstance(component.get("version"), int):
        raise ValueError("AudioComponents name/version is missing")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    try:
        validate_bundle(args.app)
    except (OSError, ValueError, TypeError, plistlib.InvalidFileException) as error:
        print(f"Invalid macOS bundle: {error}", file=sys.stderr)
        return 1
    print("macOS app and embedded AUv3 discovery metadata: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
