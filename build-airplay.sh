#!/bin/zsh
# Builds the AirPlay receiver that CSS uses to take music straight from an iPhone, into ./build/airplay.
# It is Shairport Sync, built for classic AirPlay, with the few libraries it needs. Everything is built
# from source for macOS 15 and later, so the result runs on Macs without Homebrew.
#
# Needs Xcode, and from Homebrew: autoconf automake cmake pkgconf
set -e
cd "${0:A:h}"
ROOT="$PWD/build/airplay"
SRC="$ROOT/src" DEPS="$ROOT/deps" OUT="$ROOT/out"
JOBS=$(sysctl -n hw.ncpu)
export MACOSX_DEPLOYMENT_TARGET=15.0
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig"     # Only what is built here, never Homebrew's copies.
mkdir -p "$SRC" "$DEPS"

# fetch NAME URL SHA256: downloads a source archive, checks it and unpacks it afresh into $SRC/NAME.
fetch() {
  local file="$SRC/$1.tar"
  [[ -f "$file" ]] || curl -fsSL --retry 3 -o "$file" "$2"
  echo "$3  $file" | shasum -a 256 -c - >/dev/null || { rm -f "$file"; echo "$1: the download doesn't match its checksum" >&2; exit 1; }
  rm -rf "$SRC/$1"
  mkdir "$SRC/$1"
  tar xf "$file" -C "$SRC/$1" --strip-components 1
  cd "$SRC/$1"
}

if [[ ! -f "$DEPS/lib/libpopt.a" ]]; then
  fetch popt https://ftp.osuosl.org/pub/rpm/popt/releases/popt-1.x/popt-1.19.tar.gz \
    c25a4838fc8e4c1c8aacb8bd620edb3084a3d63bf8987fdad3ca2758c63240f9
  ./configure --prefix="$DEPS" --disable-shared --disable-nls
  make -j$JOBS install
fi

# libconfig and FFmpeg are under the LGPL, so they stay separate libraries that anyone can swap for their own build.
if [[ ! -f "$DEPS/lib/libconfig.dylib" ]]; then
  fetch libconfig https://github.com/hyperrealm/libconfig/archive/refs/tags/v1.8.3.tar.gz \
    683f723d647befcdb36e1a4a61a83ae8c89dc7959ca872a7407b6c8152104162
  cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$DEPS" -DCMAKE_INSTALL_NAME_DIR=@rpath \
    -DBUILD_SHARED_LIBS=ON -DBUILD_CXX=OFF -DBUILD_EXAMPLES=OFF -DBUILD_TESTS=OFF
  cmake --build build --target install
fi

if [[ ! -f "$DEPS/lib/libcrypto.a" ]]; then
  fetch openssl https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz \
    809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
  ./Configure darwin64-arm64-cc --prefix="$DEPS" --openssldir=/etc/ssl no-shared no-tests no-apps no-docs no-module
  make -j$JOBS
  make install_sw
fi

if [[ ! -f "$DEPS/lib/libavcodec.dylib" ]]; then
  fetch ffmpeg https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz \
    1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
  # Only what plain AirPlay sends. Without --enable-gpl and --enable-nonfree, FFmpeg stays under the LGPL.
  ./configure --prefix="$DEPS" --install-name-dir=@rpath --enable-shared --disable-static \
    --disable-autodetect --disable-everything --disable-programs --disable-doc --disable-network \
    --disable-avdevice --disable-avfilter --disable-swscale --enable-decoder=alac,aac,pcm_s16be,pcm_s16le \
    --extra-cflags="-mmacosx-version-min=15.0" --extra-ldflags="-mmacosx-version-min=15.0"
  make -j$JOBS install
fi

if [[ ! -f "$SRC/shairport-sync/shairport-sync" ]]; then
  rm -rf "$SRC/shairport-sync"
  git clone --quiet --depth 1 --branch 5.9 https://github.com/mikebrady/shairport-sync "$SRC/shairport-sync"
  cd "$SRC/shairport-sync"
  COMMIT=43e54632377e80e9486aa09a9cadcc057bf50c3e
  [[ "$(git rev-parse HEAD)" == "$COMMIT" ]] || { echo "Shairport Sync 5.9 isn't the commit CSS was tested with" >&2; exit 1; }
  autoreconf -fi
  LIBS=-liconv CPPFLAGS="-I$DEPS/include" LDFLAGS="-L$DEPS/lib -Wl,-rpath,@executable_path/../Frameworks" \
    ./configure --with-os=darwin --with-ssl=openssl --with-stdout --with-dns_sd --with-ffmpeg \
    --without-configfiles --without-create-user-group
  make -j$JOBS
fi

# Gather the program and its libraries the way they sit inside the app: MacOS/ beside Frameworks/.
rm -rf "$OUT"
mkdir -p "$OUT/MacOS" "$OUT/Frameworks" "$OUT/Licenses"
cp "$SRC/shairport-sync/shairport-sync" "$OUT/MacOS/"
libraries() { otool -L "$1" | awk 'NR > 1 { print $1 }' | grep -v -e '^/usr/lib/' -e '^/System/' || true }
pending=("$OUT/MacOS/shairport-sync")
while (( $#pending )); do
  file="$pending[1]"
  shift pending
  for library in $(libraries "$file"); do
    name="${library:t}"
    [[ "$name" == "${file:t}" ]] && continue
    install_name_tool -change "$library" "@rpath/$name" "$file"
    if [[ ! -f "$OUT/Frameworks/$name" ]]; then
      cp -L "$DEPS/lib/$name" "$OUT/Frameworks/$name"
      chmod 755 "$OUT/Frameworks/$name"
      install_name_tool -id "@rpath/$name" "$OUT/Frameworks/$name"
      pending+=("$OUT/Frameworks/$name")
    fi
  done
done

cd "$SRC"
cp popt/COPYING "$OUT/Licenses/popt.txt"
cp libconfig/COPYING.LIB "$OUT/Licenses/libconfig.txt"
cp openssl/LICENSE.txt "$OUT/Licenses/OpenSSL.txt"
cp ffmpeg/COPYING.LGPLv2.1 "$OUT/Licenses/FFmpeg.txt"
# Shairport Sync keeps its licence texts at the top of its source files.
{
  cat shairport-sync/LICENSES
  for file in shairport-sync/{*.[ch],mdns/*.[ch],FFTConvolver/*,tinyhttp/*}(.N); do
    [[ "$file" == *nqptp* ]] && continue      # Used for AirPlay 2 only, which isn't built.
    print -r -- $'\n'"== ${file#shairport-sync/}"
    awk '/\/\*/ { inside = 1 } inside { print } /\*\// { exit }' "$file"
  done
} > "$OUT/Licenses/Shairport Sync.txt"
echo "Built $OUT"
