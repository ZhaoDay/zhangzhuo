#!/usr/bin/env python3
"""Check the distributable app before packaging or after mounting a DMG."""
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path


def verify(app: Path) -> dict:
    root = Path(__file__).resolve().parent.parent
    branding = json.loads((root / "assets/branding.json").read_text())
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    binary = app / "Contents/MacOS" / branding["executableName"]
    signature = subprocess.run(
        ["codesign", "--verify", "--deep", "--strict", str(app)], capture_output=True, text=True
    )
    arch = subprocess.check_output(["lipo", "-archs", str(binary)], text=True).strip()
    load_commands = subprocess.check_output(["xcrun", "vtool", "-show-build", str(binary)], text=True)
    payload = binary.read_bytes()
    tag = branding["releaseTag"]
    checks = {
        "betaTagMatchesVersion": bool(re.fullmatch(r"v" + re.escape(branding["version"]) + r"-beta\.[1-9]\d*", tag)),
        "signatureStructureValid": signature.returncode == 0,
        "appleSiliconOnly": arch == "arm64",
        "binaryMinimumMacOS14": re.findall(r"\bminos\s+(\S+)", load_commands) == ["14.0"],
        "bundleMinimumMacOS14": info.get("LSMinimumSystemVersion") == "14.0",
        "bundleIdentityMatches": info.get("CFBundleIdentifier") == branding["bundleIdentifier"],
        "versionMatches": info.get("CFBundleShortVersionString") == branding["version"],
        "buildMatches": info.get("CFBundleVersion") == branding["build"],
        "betaChannel": info.get("ZhangzhuoReleaseChannel") == "beta",
        "releaseTagMatches": info.get("ZhangzhuoReleaseTag") == tag,
        "executableMatches": info.get("CFBundleExecutable") == branding["executableName"],
        "appNameMatches": info.get("CFBundleDisplayName") == branding["displayName"],
        "singleExecutable": sorted(p.name for p in (app / "Contents/MacOS").iterdir()) == [branding["executableName"]],
        "noDevelopmentHelpers": not (app / "Contents/Helpers").exists(),
        "noDevelopmentEntryPoints": not any(key in payload for key in (
            b"--launcher-probe", b"--shortcut-probe", b"--recovery-probe",
            b"--desktop-demo", b"--lifecycle-test-output", b"--layout-test-output",
        )),
        "usageGuideMatches": (app / "Contents/Resources/UsageGuide.md").read_bytes() == (root / "docs/usage.md").read_bytes(),
        "appIconPresent": (app / "Contents/Resources/AppIcon.icns").is_file(),
        "menuBarIconPresent": (app / "Contents/Resources/MenuBarIcon.png").is_file(),
        "noMachinePaths": b"/Users/" not in payload,
    }
    return {"passed": all(checks.values()), "tag": tag, "architecture": arch, "checks": checks}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: verify-release.py PATH_TO_APP")
    try:
        result = verify(Path(sys.argv[1]))
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(json.dumps({"passed": False, "error": str(error)}, ensure_ascii=False))
        raise SystemExit(1)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    raise SystemExit(0 if result["passed"] else 1)
