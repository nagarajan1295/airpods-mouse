"""Build AirPodsMouse.ipa on Windows (no Mac, no Xcode).

Needs LLVM (clang + ld64.lld) and an iOS SDK, e.g. from github.com/theos/sdks:
    python build.py --llvm <llvm folder> --sdk <iPhoneOS16.5.sdk>
The IPA is only ad-hoc signed: import it into LiveContainer, or re-sign it with
SideStore / Sideloadly.
"""

import argparse
import datetime
import io
import json
import plistlib
import subprocess
import zipfile
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parent.parent / "toolchain"

p = argparse.ArgumentParser()
p.add_argument("--llvm", type=Path, default=TOOLS / "llvm")
p.add_argument("--sdk", type=Path, default=TOOLS / "sdks" / "iPhoneOS16.5.sdk")
args = p.parse_args()

out = HERE / "build"
out.mkdir(exist_ok=True)
binary = out / "AirPodsMouse"
cmd = [str(args.llvm / "bin" / "clang.exe"), "-target", "arm64-apple-ios15.0",
       "-isysroot", str(args.sdk), f"--ld-path={args.llvm / 'bin' / 'ld64.lld.exe'}",
       "-fobjc-arc", "-O2", "-Wall", "-Wno-unused-parameter",
       str(HERE / "main.m"), str(HERE / "remote.m"), str(HERE / "trackpad.m"), "-o", str(binary)]
for framework in ("Foundation", "UIKit", "CoreMotion", "AVFoundation", "AVFAudio", "MediaPlayer", "CoreGraphics", "QuartzCore"):
    cmd += ["-framework", framework]
subprocess.run(cmd, check=True)

plist = {
    "CFBundleIdentifier": "com.nagarajan1295.airpodsmouse",
    "CFBundleName": "AirPodsMouse",
    "CFBundleDisplayName": "AirPods Mouse",
    "CFBundleExecutable": "AirPodsMouse",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "2.0",
    "CFBundleVersion": "11",
    "CFBundleSupportedPlatforms": ["iPhoneOS"],
    "DTPlatformName": "iphoneos",
    "LSRequiresIPhoneOS": True,
    "MinimumOSVersion": "15.0",
    "UIDeviceFamily": [1, 2],
    "CFBundleIcons": {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60"]}},
    "CFBundleIcons~ipad": {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60",
                                                                         "AppIcon76x76"]}},
    "UILaunchScreen": {},
    "UIBackgroundModes": ["audio"],  # keep streaming after leaving the app
    "UISupportedInterfaceOrientations": ["UIInterfaceOrientationPortrait",
                                         "UIInterfaceOrientationLandscapeLeft",
                                         "UIInterfaceOrientationLandscapeRight"],
    "NSMotionUsageDescription": "Reads AirPods head movement to control your PC's mouse.",
    "NSLocalNetworkUsageDescription": "Sends head movement to your PC on this Wi-Fi network.",
}

def icon(size):
    data = io.BytesIO()
    with Image.open(HERE.parent / "icon" / "icon.png") as image:
        image.resize((size, size), Image.LANCZOS).save(data, "PNG")
    return data.getvalue()


NOTES = "Apple pointer curve, Grab button, hold-to-point on the presenter pad, fixes."
ipa = out / "AirPodsMouse.ipa"
with zipfile.ZipFile(ipa, "w", zipfile.ZIP_DEFLATED) as z:
    for name, data, mode in (("AirPodsMouse", binary.read_bytes(), 0o755),
                             ("Info.plist", plistlib.dumps(plist), 0o644),
                             ("AppIcon60x60@2x.png", icon(120), 0o644),
                             ("AppIcon60x60@3x.png", icon(180), 0o644),
                             ("AppIcon76x76@2x~ipad.png", icon(152), 0o644)):
        info = zipfile.ZipInfo(f"Payload/AirPodsMouse.app/{name}")
        info.create_system = 3  # Unix, so the executable bit is kept
        info.external_attr = (0o100000 | mode) << 16
        info.compress_type = zipfile.ZIP_DEFLATED
        z.writestr(info, data)
print(f"Built {ipa} ({ipa.stat().st_size} bytes)")

# The source file LiveContainer (and the app's update button) reads; commit it
# after publishing the release it points at.
REPO = "nagarajan1295/airpods-mouse"
RAW = f"https://raw.githubusercontent.com/{REPO}/main"
source = {
    "name": "AirPods Mouse",
    "identifier": "com.nagarajan1295.airpodsmouse.source",
    "iconURL": f"{RAW}/icon/icon.png",
    "apps": [{
        "name": "AirPods Mouse",
        "bundleIdentifier": plist["CFBundleIdentifier"],
        "developerName": "nagarajan1295, based on dolamquan/airpods-mouse",
        "localizedDescription": "Move a Windows mouse with AirPods head tracking.",
        "iconURL": f"{RAW}/icon/icon.png",
        "versions": [{
            "version": plist["CFBundleShortVersionString"],
            "buildNumber": plist["CFBundleVersion"],
            "date": datetime.date.today().isoformat() + "T00:00:00Z",
            "localizedDescription": NOTES,
            "downloadURL": f"https://github.com/{REPO}/releases/latest/download/AirPodsMouse.ipa",
            "size": ipa.stat().st_size,
        }],
    }],
}
(HERE.parent / "apps.json").write_text(json.dumps(source, indent=2) + "\n", encoding="utf-8")
