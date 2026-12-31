# Third-party software in CSS.app

`CSS.dmg` contains the software below. The full license texts are inside the app, in `CSS.app/Contents/Resources/Licenses` and, for the Python packages, in each package's `.dist-info` folder under `CSS.app/Contents/Resources/python/lib/python3.12/site-packages`.

## AirPlay receiver

Built from unmodified source by [`build-airplay.sh`](build-airplay.sh), which has the exact download addresses, checksums and build options.

| Software | License |
| --- | --- |
| [Shairport Sync 5.9](https://github.com/mikebrady/shairport-sync/tree/5.9) | MIT and similar, per source file |
| [FFmpeg 9.1](https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz) | LGPL 2.1 or later |
| [libconfig 1.8.3](https://github.com/hyperrealm/libconfig/tree/v1.8.3) | LGPL 2.1 or later |
| [OpenSSL 3.5.10](https://github.com/openssl/openssl/releases/tag/openssl-3.5.10) | Apache 2.0 |
| [popt 1.19](https://ftp.osuosl.org/pub/rpm/popt/releases/popt-1.x/popt-1.19.tar.gz) | MIT |

## AirPlay sender

CPython 3.12.13 (PSF license) comes from [python-build-standalone](https://github.com/astral-sh/python-build-standalone) and includes bzip2, expat, libffi, liblzma, libuuid, mpdecimal, OpenSSL and SQLite, whose licenses are in `Python libraries.txt`. The packages and their exact versions are in [`Sender/requirements.txt`](Sender/requirements.txt).

| License | Packages |
| --- | --- |
| MIT or MIT-0 | annotated-types, attrs, cffi, charset-normalizer, ifaddr, miniaudio, pyatv, pydantic, pydantic-core, six, tabulate, tinytag, typing-inspection, urllib3 |
| Apache 2.0 | aiohttp (also MIT), aiosignal, frozenlist, multidict, propcache, requests, yarl |
| Apache 2.0 or BSD | chacha20poly1305-reuseable, cryptography |
| BSD | idna, protobuf, pycparser, srptools |
| PSF 2.0 | aiohappyeyeballs, typing-extensions |
| MPL 2.0 | [certifi](https://github.com/certifi/python-certifi) |
| LGPL 2.1 or later | [zeroconf 0.154.1](https://github.com/python-zeroconf/python-zeroconf/tree/0.154.1) |

## Control page font

The control page uses the Latin letters of [Figtree 2.002](https://github.com/erikdkennedy/figtree), kept inside [`Sources/Page.swift`](Sources/Page.swift). Figtree is under the SIL Open Font License 1.1, in [`licenses/Figtree.txt`](licenses/Figtree.txt).

## The LGPL libraries

The source code of FFmpeg, libconfig and zeroconf, exactly as used, is attached to every [release](https://github.com/rofyray/css/releases) as `lgpl-sources.tar`.

FFmpeg and libconfig are separate files in `CSS.app/Contents/Frameworks`, and zeroconf is a folder in `site-packages`. You can put your own build of any of them in its place. Sign the app again afterwards with `codesign --force --deep --sign - CSS.app`, or macOS won't open it.
