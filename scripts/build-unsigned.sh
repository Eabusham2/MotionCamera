#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p build dist
xcodebuild -version
xcrun swiftc -swift-version 5 MotionCamera/Core/MotionAnalyzer.swift Tests/main.swift -o build/motion-checks
build/motion-checks
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx13.0" MotionCamera/Camera/FrameSampler.swift MotionCamera/Camera/ClipRecorder.swift Tests/RecordingSmoke.swift -o build/recording-smoke
build/recording-smoke

marketing_version=1.0.0
if [[ -n "${MOTION_CAMERA_RELEASE_TAG:-}" ]]; then
  if [[ ! "$MOTION_CAMERA_RELEASE_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo 'Release tags must use vMAJOR.MINOR.PATCH.' >&2
    exit 1
  fi
  marketing_version="${MOTION_CAMERA_RELEASE_TAG#v}"
fi

xcodebuild \
  -project MotionCamera.xcodeproj \
  -scheme MotionCamera \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY='' \
  CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" \
  MARKETING_VERSION="$marketing_version" \
  build 2>&1 | tee build/xcodebuild.log

app='build/DerivedData/Build/Products/Release-iphoneos/MotionCamera.app'
test -f "$app/MotionCamera"
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")" = 'com.eyad.MotionCamera'
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleSupportedPlatforms:0' "$app/Info.plist")" = 'iPhoneOS'
xcrun lipo "$app/MotionCamera" -verify_arch arm64
if codesign -d "$app" >/dev/null 2>&1; then
  echo 'Expected an unsigned application, but the build has a code signature.' >&2
  exit 1
fi
if find "$app" \( -name _CodeSignature -o -name embedded.mobileprovision \) -print -quit | grep -q .; then
  echo 'Unexpected signing or provisioning files found in the unsigned build.' >&2
  exit 1
fi

staging=$(mktemp -d "${TMPDIR:-/tmp}/motioncamera-package.XXXXXX")
trap 'rm -rf "$staging"' EXIT
mkdir -p "$staging/Payload"
ditto "$app" "$staging/Payload/MotionCamera.app"
rm -f dist/MotionCamera-unsigned.ipa
ditto -c -k --keepParent "$staging/Payload" dist/MotionCamera-unsigned.ipa
unzip -tq dist/MotionCamera-unsigned.ipa
python3 - <<'PY'
import hashlib
import pathlib
import plistlib
import zipfile

ipa = pathlib.Path('dist/MotionCamera-unsigned.ipa')
with zipfile.ZipFile(ipa) as archive:
    names = archive.namelist()
    assert all(name.startswith('Payload/') or name.startswith('__MACOSX/') for name in names)
    assert 'Payload/MotionCamera.app/MotionCamera' in names
    info = plistlib.loads(archive.read('Payload/MotionCamera.app/Info.plist'))
    assert info['CFBundleIdentifier'] == 'com.eyad.MotionCamera'
    assert info['CFBundleSupportedPlatforms'] == ['iPhoneOS']
    assert info['UIDeviceFamily'] == [1, 2]
    assert not any('_CodeSignature/' in name or name.endswith('embedded.mobileprovision') for name in names)
digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
pathlib.Path('dist/SHA256SUMS.txt').write_text(f'{digest}  {ipa.name}\n')
print(f'Verified unsigned iPhone/iPad IPA: {ipa.stat().st_size:,} bytes; SHA-256 {digest}')
PY
