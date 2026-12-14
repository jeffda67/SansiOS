#!/usr/bin/env python3
"""Package SansMem.dylib into a .deb without needing dpkg/brew.

A .deb is an `ar` archive containing:
  debian-binary   ("2.0\n")
  control.tar.gz  (./control)
  data.tar.gz     (./Library/MobileSubstrate/DynamicLibraries/SansMem.dylib + .plist)

Sideloadly extracts the dylib from that path when injecting into a decrypted IPA.
No MobileSubstrate dependency is declared: on a jailed device there is no
substrate, Sideloadly does the injection itself.
"""
import gzip
import io
import os
import sys
import tarfile
import time

VERSION = os.environ.get("SANSMEM_VERSION", "0.1.0")

CONTROL = f"""Package: com.sans.sansmem
Name: SansMem
Version: {VERSION}
Architecture: iphoneos-arm64
Description: Minimal in-process memory editor for jailed iOS (inject per-game with Sideloadly). No hooks, no substrate.
Maintainer: sans
Section: Tweaks
"""

FILTER_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Filter</key>
	<dict>
		<key>Bundles</key>
		<array>
			<string>com.apple.UIKit</string>
		</array>
	</dict>
</dict>
</plist>
"""


def make_tar_gz(files):
    """files: list of (arcname, bytes, mode). Returns gzipped tar bytes."""
    tar_buffer = io.BytesIO()
    with tarfile.open(fileobj=tar_buffer, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for arcname, data, mode in files:
            info = tarfile.TarInfo(name=arcname)
            info.size = len(data)
            info.mode = mode
            info.mtime = 0
            info.uid = 0
            info.gid = 0
            info.uname = "root"
            info.gname = "wheel"
            tar.addfile(info, io.BytesIO(data))
    out = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=out, mtime=0) as gz:
        gz.write(tar_buffer.getvalue())
    return out.getvalue()


def ar_member(name, data):
    header = (
        f"{name:<16}{int(time.time()):<12}{0:<6}{0:<6}{0o100644:<8}{len(data):<10}`\n"
    ).encode("ascii")
    assert len(header) == 60, len(header)
    body = data + (b"\n" if len(data) % 2 else b"")
    return header + body


def main():
    if len(sys.argv) != 3:
        print("usage: make_deb.py <SansMem.dylib> <output.deb>", file=sys.stderr)
        return 2
    dylib_path, deb_path = sys.argv[1], sys.argv[2]
    with open(dylib_path, "rb") as fh:
        dylib = fh.read()
    if len(dylib) < 4:
        print(f"error: {dylib_path} is too small to be a dylib", file=sys.stderr)
        return 1

    control_tar = make_tar_gz([("./control", CONTROL.encode(), 0o644)])
    data_tar = make_tar_gz([
        ("./Library/MobileSubstrate/DynamicLibraries/SansMem.dylib", dylib, 0o755),
        ("./Library/MobileSubstrate/DynamicLibraries/SansMem.plist",
         FILTER_PLIST.encode(), 0o644),
    ])

    deb = b"!<arch>\n"
    deb += ar_member("debian-binary", b"2.0\n")
    deb += ar_member("control.tar.gz", control_tar)
    deb += ar_member("data.tar.gz", data_tar)

    os.makedirs(os.path.dirname(os.path.abspath(deb_path)), exist_ok=True)
    with open(deb_path, "wb") as fh:
        fh.write(deb)
    print(f"wrote {deb_path} ({len(deb)} bytes, dylib {len(dylib)} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
