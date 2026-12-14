#!/bin/bash
# Build SansMem.dylib (arm64 + arm64e, iOS 26.0+, runs on iOS 27) and SansMem.deb.
# Runs on macOS with Xcode (locally or GitHub Actions macos runner).
# No Theos, no brew installs: xcrun clang + python3 only.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${SANSMEM_VERSION:-0.1.0}"
export SANSMEM_VERSION="$VERSION"
DEPLOY_TARGET="26.0"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "iPhoneOS SDK: $SDK_VERSION ($SDK_PATH)"
xcodebuild -version || true

# GitHub macos-26 runners ship the iPhoneOS 26.5 SDK (no iOS 27 SDK yet),
# so the minimum OS is 26.0; the dylib still loads and runs on iOS 27.
SDK_MAJOR="${SDK_VERSION%%.*}"
if [ "$SDK_MAJOR" -lt 26 ]; then
  echo "error: iPhoneOS SDK $SDK_VERSION is too old for deployment target $DEPLOY_TARGET." >&2
  echo "Use a newer Xcode / macOS runner image (macos-26 or later)." >&2
  exit 1
fi

mkdir -p build dist
for ARCH in arm64 arm64e; do
  echo "== building $ARCH =="
  xcrun clang \
    -arch "$ARCH" \
    -isysroot "$SDK_PATH" \
    -miphoneos-version-min="$DEPLOY_TARGET" \
    -fobjc-arc \
    -O2 \
    -Wall -Wextra \
    -Wno-unused-parameter \
    -dynamiclib \
    -install_name "@rpath/SansMem.dylib" \
    -framework Foundation \
    -framework UIKit \
    -framework CoreGraphics \
    -o "build/SansMem-$ARCH.dylib" \
    src/SansMem.m
done

xcrun lipo -create build/SansMem-arm64.dylib build/SansMem-arm64e.dylib \
  -output dist/SansMem.dylib

# Ad-hoc sign so the dylib is well-formed; Sideloadly re-signs on injection.
codesign --force --sign - dist/SansMem.dylib

python3 tools/make_deb.py dist/SansMem.dylib "dist/com.sans.sansmem_${VERSION}_iphoneos-arm64.deb"
cp "dist/com.sans.sansmem_${VERSION}_iphoneos-arm64.deb" dist/SansMem.deb

echo "== verify =="
xcrun lipo -info dist/SansMem.dylib
file dist/SansMem.dylib
python3 - <<'PY'
import io, tarfile
with open("dist/SansMem.deb", "rb") as fh:
    data = fh.read()
assert data[:8] == b"!<arch>\n", "deb is not an ar archive"
# Walk ar members and list data.tar.gz contents.
offset = 8
members = {}
while offset + 60 <= len(data):
    header = data[offset:offset + 60]
    name = header[0:16].decode().strip()
    size = int(header[48:58].decode().strip())
    members[name] = data[offset + 60:offset + 60 + size]
    offset += 60 + size + (size % 2)
print("deb members:", ", ".join(members))
assert members["debian-binary"].strip() == b"2.0"
with tarfile.open(fileobj=io.BytesIO(members["data.tar.gz"]), mode="r:gz") as tar:
    names = tar.getnames()
print("data.tar.gz:", ", ".join(names))
assert "./Library/MobileSubstrate/DynamicLibraries/SansMem.dylib" in names
assert "./Library/MobileSubstrate/DynamicLibraries/SansMem.plist" in names
with tarfile.open(fileobj=io.BytesIO(members["control.tar.gz"]), mode="r:gz") as tar:
    control = tar.extractfile("./control").read().decode()
print(control)
assert "Package: com.sans.sansmem" in control
assert "mobilesubstrate" not in control.lower(), "must not depend on substrate"
print("deb verification OK")
PY

ls -lh dist/
echo "Done: dist/SansMem.dylib and dist/SansMem.deb"
