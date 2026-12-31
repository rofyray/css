"""Plays the sound CSS hands over on an AirPlay speaker, exactly on time.

CSS starts this program ahead of time, because loading takes seconds, and it waits for
one line of JSON that says what to do.

{"job": "play", ...} is followed by plain sound: 16-bit big-endian stereo at 44.1 kHz,
sample after sample without gaps. The JSON says which speaker to play on and at which
moment, on the Mac's uptime clock, the first sample belongs. Every later sample belongs
1/44100 s after the one before, so this program always knows which sample the speaker
should be playing.

{"job": "pair", "host": ...} pairs with a speaker: it asks the speaker to show its code,
reads {"pin": ...} and answers with the pairing key.

{"job": "scan"} lists the AirPlay speakers on the network.

It answers on its output with one JSON object per line: what it is doing, and trouble.
"""

import asyncio
import json
import os
import signal
import socket
import sys
import threading
import time

import pyatv
from pyatv import exceptions
from pyatv.const import PairingRequirement, Protocol
from pyatv.interface import MediaMetadata
import pyatv.protocols.raop as raop
from pyatv.protocols.raop import timing
from pyatv.protocols.raop.audio_source import AudioSource
from pyatv.protocols.raop.protocols import StreamContext

RATE = 44100
FRAME = 4  # bytes in one stereo sample
NTP_TO_UNIX = 0x83AA7E80  # seconds from 1900 to 1970

# pyatv keeps time with the wall clock, which the Mac adjusts now and then. The uptime
# clock never jumps, and CSS keeps time with it for every other speaker too.
WALL0, UPTIME0 = time.time_ns(), time.monotonic_ns()


def ntp_now() -> int:
    ns = WALL0 + time.monotonic_ns() - UPTIME0
    seconds, rest = divmod(ns, 1_000_000_000)
    return ((seconds + NTP_TO_UNIX) << 32) | ((rest << 32) // 1_000_000_000)


timing.ntp_now = ntp_now

# The stream's own counters are made deep inside pyatv. Keep hold of them when a stream starts.
current = {}
_reset = StreamContext.reset


def reset(self):
    _reset(self)
    current["context"] = self


StreamContext.reset = reset


def say(**event):
    try:
        print(json.dumps(event), flush=True)
    except (BrokenPipeError, ValueError):
        pass  # CSS has stopped listening


class Inbox:
    """The sound CSS has sent and that hasn't been played yet. Filled by its own thread."""

    def __init__(self, source):
        self.source = source
        self.lock = threading.Lock()
        self.data = bytearray()
        self.base = 0  # index of the first sample in data
        self.ended = False
        threading.Thread(target=self.fill, daemon=True).start()

    def fill(self):
        while True:
            try:
                chunk = os.read(self.source, 65536)
            except OSError:
                chunk = b""
            if not chunk:
                break
            with self.lock:
                self.data += chunk
        self.ended = True

    def take(self, index, frames):
        """`frames` samples from `index` on, silent where CSS sent nothing. Also how many were missing
        and how many seconds of sound are still in hand."""
        with self.lock:
            have = len(self.data) // FRAME
            old = min(max(index - self.base, 0), have)  # too late to play
            if old:
                del self.data[: old * FRAME]
                self.base += old
                have -= old
            before = min(max(self.base - index, 0), frames)  # asked for sound from before CSS started
            first = max(index, self.base) - self.base
            count = max(min(frames - before, have - first), 0)
            sound = bytes(self.data[first * FRAME : (first + count) * FRAME])
            in_hand = (have - first - count) / RATE
        missing = frames - before - count
        return b"\0" * (before * FRAME) + sound + b"\0" * (missing * FRAME), missing, in_hand


class Feed(AudioSource):
    """Hands pyatv the samples that belong at the moment each packet will be played."""

    def __init__(self, inbox, first_plays_at):
        self.inbox = inbox
        self.first_plays_at = first_plays_at  # uptime clock, ns
        self.offset = None
        self.sent = 0
        self.missed = 0
        self.least = None
        self.told = time.monotonic()
        self.stopping = False

    async def readframes(self, nframes: int) -> bytes:
        context = current["context"]
        if self.stopping or self.inbox.ended:
            # Hang up at once instead of playing out the last second and a half.
            context.padding_sent = context.latency
            return self.NO_FRAMES
        if self.offset is None:
            # The speaker follows our clock and plays the stream's sample n when that clock
            # reads (start_ts + latency + n) / RATE seconds.
            plays_ns = (context.start_ts + context.latency) * 1_000_000_000 // RATE
            plays_uptime = UPTIME0 + plays_ns - NTP_TO_UNIX * 1_000_000_000 - WALL0
            self.offset = round((plays_uptime - self.first_plays_at) * RATE / 1e9)
            say(event="playing")
        sound, missing, in_hand = self.inbox.take(self.sent + self.offset, nframes)
        self.sent += nframes
        self.missed += missing
        self.least = in_hand if self.least is None else min(self.least, in_hand)
        now = time.monotonic()
        if now - self.told >= 1:
            say(event="status", missedMs=round(self.missed * 1000 / RATE), inHandMs=round(self.least * 1000))
            self.told, self.least = now, None
        return sound

    async def get_metadata(self) -> MediaMetadata:
        return MediaMetadata(title="CSS", artist="Cee Surround System")

    @property
    def sample_rate(self) -> int:
        return RATE

    @property
    def channels(self) -> int:
        return 2

    @property
    def sample_size(self) -> int:
        return 2

    @property
    def duration(self) -> int:
        return 24 * 3600


def read_line(source):
    """One line, read byte by byte so that nothing after it is swallowed."""
    line = bytearray()
    while True:
        byte = os.read(source, 1)
        if not byte or byte == b"\n":
            return bytes(line)
        line += byte


async def find(host, name, loop):
    found = await pyatv.scan(loop, hosts=[host], timeout=4)
    if name and not (found and found[0].name == name):
        # The network may have given it a new address. Look for it by name.
        found = [speaker for speaker in await pyatv.scan(loop, timeout=5) if speaker.name == name]
        if found:
            say(event="moved", host=str(found[0].address))
    if not found:
        raise RuntimeError("The speaker didn't answer. Check that it is on and on the same Wi-Fi.")
    return found[0]


def is_this_mac(address):
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        probe.connect((address, 9))
        return probe.getsockname()[0] == address
    except OSError:
        return False
    finally:
        probe.close()


async def scan(start):
    for speaker in await pyatv.scan(asyncio.get_running_loop(), timeout=5):
        service = speaker.get_service(Protocol.RAOP)
        # CSS's own AirPlay name and this Mac's AirPlay receiver would only play CSS back to itself.
        if service is None or speaker.name == start.get("skip") or is_this_mac(str(speaker.address)):
            continue
        say(event="found", name=speaker.name, host=str(speaker.address),
            needsCode=service.pairing != PairingRequirement.NotNeeded)
    say(event="scanned")


async def play(start):
    loop = asyncio.get_running_loop()
    late = (time.monotonic_ns() - start["now"]) / 1e9
    if not -0.05 < late < 30:
        raise RuntimeError(f"The clocks of CSS and its sender don't agree ({late:.3f} s apart)")

    inbox = Inbox(0)
    feed = Feed(inbox, start["firstPlaysAt"])
    say(event="connecting")
    config = await find(start["host"], start.get("name"), loop)
    if start.get("credentials"):
        config.set_credentials(Protocol.RAOP, start["credentials"])
    speaker = await pyatv.connect(config, loop)

    def stop():
        feed.stopping = True

    loop.add_signal_handler(signal.SIGTERM, stop)
    loop.add_signal_handler(signal.SIGINT, stop)

    async def open_feed(*_):
        return feed

    raop.open_source = open_feed
    try:
        await speaker.stream.stream_file("css", metadata=await feed.get_metadata())
    except Exception:  # pylint: disable=broad-except
        # Hanging up can fail when the speaker has already let go. That is no trouble.
        if not (feed.stopping or inbox.ended):
            raise
    finally:
        await asyncio.gather(*speaker.close(), return_exceptions=True)
    say(event="ended")


async def pair(start):
    loop = asyncio.get_running_loop()
    config = await find(start["host"], None, loop)
    pairing = await pyatv.pair(config, Protocol.RAOP, loop, name="CSS")
    wait = f"{config.name} wants a short wait after wrong codes. Try again in a minute."
    try:
        try:
            await pairing.begin()
        except exceptions.BackOffError:
            raise RuntimeError(wait) from None
        except exceptions.PairingError:
            raise RuntimeError(f"{config.name} didn't show a code. Check that it is on, then try again.") from None
        say(event="code", name=config.name)
        # Read off the loop, so the connection to the speaker is looked after while the person types.
        answer = json.loads(await loop.run_in_executor(None, read_line, 0) or b"{}")
        if "pin" not in answer:
            return
        pairing.pin(answer["pin"])
        try:
            await pairing.finish()
        except exceptions.BackOffError:
            raise RuntimeError(wait) from None
        except exceptions.PairingError:
            raise RuntimeError("That code wasn't right. Try again.") from None
        if not pairing.has_paired:
            raise RuntimeError("That code wasn't right. Try again.")
        say(event="paired", name=config.name, credentials=pairing.service.credentials)
    finally:
        await pairing.close()


def main():
    start = json.loads(read_line(0) or b"{}")
    job = {"play": play, "pair": pair, "scan": scan}.get(start.get("job"))
    if job is None:
        return  # CSS has gone, or had no use for this sender
    try:
        asyncio.run(job(start))
    except exceptions.AuthenticationError:
        say(event="error", message="The speaker no longer accepts CSS. Forget it, then find and pair it again.", pairing=True)
        sys.exit(1)
    except Exception as problem:  # pylint: disable=broad-except
        say(event="error", message=str(problem) or type(problem).__name__)
        sys.exit(1)


main()
