#!/bin/zsh
# Packs build/CSS.app into build/CSS.dmg, the file people download. Run build-airplay.sh and build.sh first.
set -e
cd "${0:A:h}"
APP="build/CSS.app"
[[ -x "$APP/Contents/MacOS/shairport-sync" ]] || { echo "Run build-airplay.sh, then build.sh, first" >&2; exit 1; }

# A library from outside the app, or one built for a newer macOS, works on this Mac and fails on someone else's.
find "$APP" -type f | while read -r file; do
  [[ "$(file -b "$file")" == Mach-O* ]] || continue
  for library in $(otool -arch arm64 -l "$file" | awk '/cmd LC_/ { load = /LC_LOAD/ } load && / name / { print $2 }'); do
    case "$library" in
      /usr/lib/*|/System/*) ;;
      @rpath/*) [[ -f "$APP/Contents/Frameworks/${library:t}" ]] ;;
      *) false ;;
    esac || { echo "$file needs $library, which isn't in the app" >&2; exit 1; }
  done
  minimum=$(otool -arch arm64 -l "$file" | awk '/minos/ { print int($2); exit }')
  (( ${minimum:-0} <= 15 )) || { echo "$file needs macOS $minimum" >&2; exit 1; }
done

# Libraries remember the folder they were built in. For a release, build in a folder that says nothing about you.
grep -rqa -- "$HOME/" "$APP" && echo "Note: the app contains the path of your home folder. Build in /tmp to avoid that."

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
chmod 755 "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f build/CSS.dmg
hdiutil create -quiet -volname CSS -srcfolder "$STAGE" -fs HFS+ -format UDZO build/CSS.dmg
echo "Built build/CSS.dmg"
