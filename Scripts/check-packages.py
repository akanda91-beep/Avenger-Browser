"""Check direct dependency origins, versions and recorded revisions before archiving."""
import json
import re
import sys
from pathlib import Path

expected = {
    "https://github.com/weichsel/zipfoundation": "0.9.21",
    "https://github.com/tylerjonesio/vlckit-spm": "3.6.0",
}
lock = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
for pin in lock["pins"]:
    location = pin["location"].lower().rstrip("/").removesuffix(".git")
    state = pin["state"]
    if not re.fullmatch(r"[0-9a-f]{40}", state.get("revision") or ""):
        sys.exit(f"Missing package revision for {location}")
    if location in expected and expected.pop(location) != state.get("version"):
        sys.exit(f"Unexpected package version for {location}")
    print(location, state.get("version"), state["revision"])
if expected:
    sys.exit(f"Missing required packages at expected origins: {sorted(expected)}")
