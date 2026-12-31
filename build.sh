#!/bin/zsh
# Builds CSS.app (Cee Surround System) in ./build, with everything it needs inside.
# Run build-airplay.sh once before it, or the app won't show up on an iPhone as a speaker.
#
# Needs Xcode and uv (https://docs.astral.sh/uv/).
set -e
cd "${0:A:h}"
VERSION="${VERSION:-0.2.0}"
APP="build/CSS.app"
RESOURCES="$APP/Contents/Resources"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$RESOURCES/Licenses"
swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 Sources/*.swift -o "$APP/Contents/MacOS/CSS"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.cee.surround</string>
<key>CFBundleName</key><string>CSS</string>
<key>CFBundleDisplayName</key><string>CSS</string>
<key>CFBundleExecutable</key><string>CSS</string>
<key>CFBundleIconFile</key><string>CSS</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSAudioCaptureUsageDescription</key><string>CSS captures the sound your Mac is playing so it can send it to all your speakers.</string>
<key>NSMicrophoneUsageDescription</key><string>CSS listens to each speaker's test sound to line them up. Nothing is saved or sent.</string>
<key>NSLocalNetworkUsageDescription</key><string>CSS finds and plays to AirPlay speakers on your Wi-Fi, and lets your iPhone control it.</string>
</dict></plist>
P

# The app icon in every size macOS asks for, the menu bar icon and the iPhone's Home Screen icon.
ICONS="build/CSS.iconset"
rm -rf "$ICONS"
mkdir "$ICONS"
for size in 16 32 128 256 512; do
  sips -z $size $size Art/icon.png --out "$ICONS/icon_${size}x$size.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) Art/icon.png --out "$ICONS/icon_${size}x$size@2x.png" >/dev/null
done
iconutil -c icns "$ICONS" -o "$RESOURCES/CSS.icns"
rm -rf "$ICONS"
cp Art/mark.svg Art/phone-icon.png "$RESOURCES/"

cp LICENSE "$RESOURCES/Licenses/CSS.txt"
cp THIRD_PARTY_NOTICES.md licenses/Figtree.txt "$RESOURCES/Licenses/"

# The AirPlay receiver.
if [[ -d build/airplay/out ]]; then
  cp build/airplay/out/MacOS/* "$APP/Contents/MacOS/"
  cp build/airplay/out/Frameworks/* "$APP/Contents/Frameworks/"
  cp build/airplay/out/Licenses/* "$RESOURCES/Licenses/"
else
  echo "Without the AirPlay receiver. Run build-airplay.sh first to include it."
fi

# The sender for AirPlay speakers is a Python program. It gets a Python of its own with the libraries
# in Sender/requirements.txt, made once and kept in build/python. Delete that folder to make it again.
if [[ ! -f build/python/ready ]]; then
  rm -rf build/python build/python-download
  uv python install --quiet --no-bin --install-dir build/python-download 3.12.13
  mv build/python-download/cpython-3.12.13-*(/) build/python
  rm -rf build/python-download
  # Parts that the sender never uses: Tk, the headers, pip and the test suite.
  rm -rf build/python/{include,share,lib/pkgconfig,lib/libpython3.12.dylib} build/python/lib/{itcl,tcl,tk,thread,libtcl}*(N) \
    build/python/lib/python3.12/{test,idlelib,tkinter,turtledemo,ensurepip,EXTERNALLY-MANAGED,config-*,lib-dynload/_tkinter*,site-packages/pip*}(N)
  uv pip install --quiet --python build/python/bin/python3.12 --require-hashes --only-binary :all: -r Sender/requirements.txt
  find build/python/bin -mindepth 1 ! -name python3 ! -name python3.12 -delete
  # Compiled ahead of time, because the app can't write into itself once it is signed.
  build/python/bin/python3.12 -m compileall -q -s build/python --invalidation-mode unchecked-hash build/python/lib/python3.12
  touch build/python/ready
fi
cp -Rc build/python "$RESOURCES/python"
rm "$RESOURCES/python/ready"
cp Sender/airplay_sender.py "$RESOURCES/"
cp build/python/lib/python3.12/LICENSE.txt "$RESOURCES/Licenses/Python.txt"
cp Sender/python-libraries.txt "$RESOURCES/Licenses/Python libraries.txt"

# A signature that stays the same keeps the microphone and sound permissions between builds.
# make-signing.sh makes one in build/signing. Without it the app is signed ad hoc and macOS asks again.
KEYCHAIN="$PWD/build/signing/css.keychain-db"
if [[ -f "$KEYCHAIN" ]]; then
  security unlock-keychain -p "$(<build/signing/password)" "$KEYCHAIN"
  IDENTITY=(--keychain "$KEYCHAIN" --sign "CSS Local Signing")
else
  IDENTITY=(--sign "${SIGN_ID:--}")
fi
# Everything inside is signed before the app around it.
find "$RESOURCES/python" "$APP/Contents/Frameworks" -type f \( -name '*.so' -o -name '*.dylib' -o -path '*/bin/python3.12' \) \
  -exec codesign --force "${IDENTITY[@]}" {} +
[[ -f "$APP/Contents/MacOS/shairport-sync" ]] && codesign --force "${IDENTITY[@]}" "$APP/Contents/MacOS/shairport-sync"
codesign --force "${IDENTITY[@]}" "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"
