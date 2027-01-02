"""Check direct dependency origins, versions and recorded revisions before archiving."""
import json
import plistlib
import re
import sys
from pathlib import Path

expected = {
    "https://github.com/weichsel/zipfoundation": "0.9.21",
    "https://github.com/videolan/vlckit": "4.0.0-a22",
}
lock = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
for pin in lock["pins"]:
    location = pin["location"].lower().rstrip("/").removesuffix(".git")
    state = pin["state"]
    if not re.fullmatch(r"[0-9a-f]{40}", state.get("revision") or ""):
        sys.exit(f"Missing package revision for {location}")
    if location in expected and expected.pop(location) != state.get("version"):
        sys.exit(f"Unexpected package version for {location}")
    if location == "https://github.com/videolan/vlckit" and state["revision"] != "5d3535a664e7815765a5cee40d9b22527d7299cc":
        sys.exit("Revalidate VLC header corrections before changing revision")
    print(location, state.get("version"), state["revision"])
if expected:
    sys.exit(f"Missing required packages at expected origins: {sorted(expected)}")

# Build #79 diagnostics. Change only headers in the resolved device slice.
# Swift's name belongs on the enum definition in VLCMedia.h, not its forward declaration.
def correct_headers(headers):
    edits = {}
    imports = {
        "VLCMediaListPlayer.h": [
            "VLCMediaPlayer.h"
        ],
        "VLCMediaParser.h": [
            "VLCMedia.h"
        ],
        "VLCMediaDownloader.h": [
            "VLCMedia.h",
            "VLCMediaList.h",
            "VLCMediaSlave.h"
        ],
        "VLCAdjustFilter.h": [
            "VLCFilter.h"
        ],
        "VLCConsoleLogger.h": [
            "VLCLogging.h"
        ],
        "VLCFileLogger.h": [
            "VLCLogging.h"
        ],
        "VLCLogMessageFormatter.h": [
            "VLCLogging.h"
        ]
    }
    for name, dependencies in imports.items():
        edits[name] = [(f'#import "{dep}"', f'#import <VLCKit/{dep}>') for dep in dependencies]

    forward = "typedef NS_ENUM(NSInteger, VLCMediaTrackType)"
    edits["VLCMediaPlayer.h"] = [
        (forward + " NS_SWIFT_NAME(VLCMedia.TrackType);", forward + ";"),
        ("selectedId:(NSString *)unselectedId", "selectedId:(NSString *)selectedId"),
        (r"\param offset interval requested from current time, in milliseconds." + "\n" + r" * \param completion",
         r"\param interval interval requested from current time, in milliseconds." + "\n" + r" * \param completion"),
    ]
    edits["VLCFilter.h"] = [
        (r"\param anotherFilter", r"\param otherFilter Source filter whose settings are copied.")
    ]
    pending = {}
    count = 0
    for name, replacements in edits.items():
        path = headers / name
        if path.is_symlink() or not path.is_file():
            sys.exit(f"Unexpected VLC header path: {path}")
        original = content = path.read_text(encoding="utf-8")
        for before, after in replacements:
            if content.count(before) == 1 and after not in content:
                content = content.replace(before, after)
                count += 1
            elif before in content or content.count(after) != 1:
                sys.exit(f"Review unexpected header contents in {name}: {before}")
        if content != original:
            pending[path] = content
    for path, content in pending.items():
        path.write_text(content, encoding="utf-8")
    print(f"VLCKit device headers verified: {count} corrections applied, 14 warning locations covered")


root = Path(sys.argv[1]).resolve().parent / "SourcePackages" / "artifacts"
[bundle] = root.glob("*/*/VLCKit.xcframework")
with (bundle / "Info.plist").open("rb") as stream:
    libraries = plistlib.load(stream)["AvailableLibraries"]
[device] = [item for item in libraries if item["SupportedPlatform"] == "ios"
            and not item.get("SupportedPlatformVariant") and "arm64" in item["SupportedArchitectures"]]
headers = (bundle / device["LibraryIdentifier"] / device["LibraryPath"] / "Headers").resolve()
if not headers.is_relative_to(bundle.resolve()) or headers.parent.name != "VLCKit.framework":
    sys.exit("Unexpected VLCKit device slice")
correct_headers(headers)
