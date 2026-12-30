"""Put the watch app inside an iPhone app you already have installed.

    python watch/embed.py YourApp.ipa WristTest.ipa TEAMID

A free Apple ID allows three apps on an iPhone. Installing the result over the
app you already have (same Apple ID) updates it, so it needs no new slot.
"""

from __future__ import annotations

import plistlib
import re
import sys
import zipfile
from pathlib import Path

WATCH = re.compile(r"^Payload/[^/]+\.app/Watch/[^/]+\.app/")


def app_root(names: list[str]) -> str:
    for name in names:
        match = re.match(r"^(Payload/[^/]+\.app/)Info\.plist$", name)
        if match:
            return match[1]
    raise SystemExit("That file has no app in it")


def patched(data: bytes, **values: str) -> bytes:
    plist = plistlib.loads(data)
    plist.update(values)
    return plistlib.dumps(plist, fmt=plistlib.FMT_BINARY if data.startswith(b"bplist") else plistlib.FMT_XML)


def embed(host: Path, watch: Path, team: str, out: Path) -> str:
    """Writes the combined app to `out`; returns the identifier it must be installed as."""
    with zipfile.ZipFile(host) as hz, zipfile.ZipFile(watch) as wz, zipfile.ZipFile(out, "w") as oz:
        root = app_root(hz.namelist())
        app = plistlib.loads(hz.read(root + "Info.plist"))
        ident = app["CFBundleIdentifier"]
        # iOS expects a watch app to carry the same version as the app it arrives in
        versions = {k: app[k] for k in ("CFBundleShortVersionString", "CFBundleVersion") if k in app}
        installed = ident if ident.endswith("." + team) else f"{ident}.{team}"  # as iloader renames it
        for info in hz.infolist():
            if not info.filename.startswith(root + "Watch/"):  # replaces any watch app it had
                oz.writestr(info, hz.read(info))
        for info in wz.infolist():
            found = WATCH.match(info.filename)
            if not found:
                continue
            data = wz.read(info)
            rest = info.filename[found.end():]
            if rest == "Info.plist":
                data = patched(data, CFBundleIdentifier=installed + ".watchkitapp",
                               WKCompanionAppBundleIdentifier=installed, **versions)
            info.filename = root + "Watch/Watch.app/" + rest
            oz.writestr(info, data)
    return installed


def main() -> None:
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    host, watch, team = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
    out = host.with_name(host.stem + "-with-watch.ipa")
    print(f"Wrote {out}\nIt will install as {embed(host, watch, team, out)}")


if __name__ == "__main__":
    main()
