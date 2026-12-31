<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo-dark.png">
    <img src="docs/logo.png" alt="CSS: Cee Surround System" width="380">
  </picture>
</h1>

CSS plays your music on every speaker in the house at the same time, whatever brand they are. It is a small Mac app that sends one source to your Bluetooth speakers, your Apple TV and your Mac's own speakers, and holds each one back just enough that you hear them together.

Play from your iPhone, or play whatever the Mac is playing. Control all of it from a page on your phone.

![The CSS control page in light and dark, and the page that adds a speaker](docs/control-page.png)

## Install on a Mac

You need a Mac with Apple silicon (M1 or later) and macOS 15 or later.

**[Download CSS.dmg](https://github.com/rofyray/css/releases/latest/download/CSS.dmg)**

1. Open `CSS.dmg` and drag **CSS** onto **Applications**.
2. Open CSS from Applications. macOS says that it can't verify the app. Click **Done**.
3. Open **System Settings > Privacy & Security**, scroll down to **Security** and click **Open Anyway** next to the message about CSS. Confirm with your password. The button stays for about an hour after step 2.
4. Look for the CSS icon, three open rings around a dot, in the menu bar at the top of the screen. CSS has no window or Dock icon of its own.

macOS asks for step 3 because CSS isn't notarized, which takes a paid Apple developer account. You do it once per download. If you would rather not trust a download, [build it yourself](#build-it-yourself).

There is nothing else to install. The app carries its own AirPlay receiver and its own Python.

### No Mac?

A Raspberry Pi 5 can do the same job. That version is new and [hasn't run on a real Pi yet](linux/README.md), so expect rough edges.

## Set up your speakers

**Bluetooth speakers.** Connect each one to the Mac in **System Settings > Bluetooth**. They then appear in CSS by themselves.

**Apple TV and other AirPlay speakers.** On the CSS page, press **+**, then **Pair** or **Add** next to the speaker. If the speaker shows a code, type it in.

**Your iPhone as the remote.** Click the menu bar icon, choose **Control from iPhone** and scan the code with the phone's camera. The phone has to be on the same Wi-Fi as the Mac. To use the page on the Mac itself, choose **Open controls**.

Then turn on the speakers you want with their switches, and drag a tube to set its volume.

## Play something

| To play | Do this |
| --- | --- |
| Music from your iPhone | Pick **CSS** in the iPhone's AirPlay list. CSS starts when the music does. |
| Whatever the Mac is playing | Press **Mac sound** on the page. |
| Nothing | Press the red stop button, or choose **Stop all sound** in the menu. |

Everything plays a little late, by about two seconds when an AirPlay speaker is on, because the fast speakers wait for the slow ones. That suits music. It doesn't suit video or games, where the picture won't wait.

## Line the speakers up

Bluetooth speakers all add their own delay, and most of them don't report it correctly. CSS measures it instead.

1. Put the Mac where you listen, and start playing music.
2. Press **Line up**. Each speaker plays a few short sounds in turn while the Mac's microphone listens. Keep the room quiet until it finishes.
3. The music comes back, lined up.

A Bluetooth speaker's delay can change by a few hundredths of a second each time it starts, so line up again if you hear an echo. You can also press **Timing test** and move a speaker earlier or later by ear, in steps of 5 or 50 ms. **Left**, **Both sides** and **Right** choose which side of the stereo sound a speaker plays.

## What macOS will ask

| Request | Why |
| --- | --- |
| System audio recording | To send the Mac's own sound to your speakers. Asked the first time you press **Mac sound**. |
| Microphone | To line the speakers up. The recording stays in memory and is thrown away. |
| Local network | To find AirPlay speakers and let your iPhone reach the control page. |
| Incoming connections | Only if the Mac's firewall is on. Without it the iPhone can't reach CSS. |

CSS has no accounts and no analytics, and it sends nothing to the internet. The control page is served over plain HTTP on your own network, on port 8787, and every command needs the private key inside the link you scan. Anyone who has that link and is on your Wi-Fi can do everything the page does, including playing the Mac's sound on an AirPlay speaker of their own, so share it only with people you trust. To make old links stop working, quit CSS, run `defaults delete local.cee.surround key` in Terminal and open CSS again. The AirPlay speaker named CSS is open to anyone on your Wi-Fi, like most AirPlay speakers.

## What works so far

CSS is at version 0.1. It has been used in one home, with three Bluetooth speakers and an Apple TV 4K playing at once. HomePods and AirPlay speakers from other makers are untested, so [reports](https://github.com/rofyray/css/issues) about those help.

Three Bluetooth speakers is about as many as one Mac handles. Past that, or far from the Mac, expect dropouts. A speaker that can be reached through an Apple TV or a cable is better off that way.

## When something is wrong

**CSS isn't in the iPhone's AirPlay list.** Check that the phone and the Mac are on the same Wi-Fi and that CSS is allowed in **System Settings > Privacy & Security > Local Network**. Guest networks often keep devices from seeing each other.

**A soundbar stays silent.** Many soundbars ignore Bluetooth while the TV input is active. Switch the bar to Bluetooth, or turn on the setting that lets Bluetooth take over.

**A speaker sounds like a phone call.** The Mac is using that speaker's microphone. Choose another one in **System Settings > Sound > Input**.

**Line up can't hear a speaker.** Turn it up and move the Mac closer. End any call that is using the microphone.

**The control page says to open the link from the menu.** Scan the code under **Control from iPhone** again.

**CSS says it can't show its controls.** Another app is using port 8787. Quit that app and open CSS again.

**An AirPlay speaker refuses to play.** Press **+**, then **Forget**, and pair it again.

## Remove CSS

Quit it from the menu bar and drag it from Applications to the Trash. To clear its settings and pairing keys as well, run this in Terminal:

```sh
defaults delete local.cee.surround
rm -r ~/Library/Application\ Support/CSS
```

## Build it yourself

You need Xcode, [uv](https://docs.astral.sh/uv/) and a few tools from Homebrew:

```sh
brew install autoconf automake cmake pkgconf uv
git clone https://github.com/rofyray/css
cd css
./build-airplay.sh   # the AirPlay receiver and its libraries, needed once
./make-signing.sh    # optional: a signature of your own, so macOS remembers permissions between builds
./build.sh           # build/CSS.app
./make-dmg.sh        # optional: build/CSS.dmg
```

`build-airplay.sh` compiles OpenSSL and FFmpeg, so it takes a while the first time. A copy you built yourself opens without step 3 above.

### How it works

One clock fills a shared timeline with sound. Each speaker reads from that timeline at its own delay, and speeds up or slows down by a fraction of a percent to cancel the drift between its clock and the Mac's.

| File | What it does |
| --- | --- |
| `Sources/Audio.swift` | The timeline, the capture of the Mac's sound, and playing to the Mac's own outputs |
| `Sources/Align.swift` | The line-up sounds and finding them again in the recording |
| `Sources/Engine.swift` | Which source plays on which speakers, saved settings, pairing |
| `Sources/AirPlay.swift` | Receiving music from an iPhone, through Shairport Sync |
| `Sources/Network.swift`, `Sender/` | Playing to AirPlay speakers, through pyatv |
| `Sources/Server.swift`, `Sources/Page.swift` | The control page and its small web server |
| `Art/` | The app icon, the menu bar icon and the iPhone's Home Screen icon |

## License

CSS is under the [MIT license](LICENSE). The app also contains open-source software under other licenses, listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

CSS is an independent project and isn't affiliated with Apple. AirPlay, Apple TV, HomePod, iPhone and Mac are trademarks of Apple Inc.
