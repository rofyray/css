"""Music arriving from an iPhone. Shairport Sync makes the Pi show up as the AirPlay speaker "CSS"."""

import logging
import os
import subprocess
import tempfile
import threading
import time
from pathlib import Path

import numpy as np

from .timeline import RATE, interpolate, silence

log = logging.getLogger(__name__)

NAME = "CSS"
STREAM_RATE = 44_100  # what Shairport Sync 4 always hands over
SETTINGS = f"""general = {{ name = "{NAME}"; output_backend = "stdout"; volume_range_db = 40; }};
"""


class Stream:
    """The phone's sound waiting to be played. One thread writes it and the source's thread reads it."""

    CAPACITY = 1 << 18  # frames, about 6 seconds
    MASK = CAPACITY - 1
    CUSHION = 0.25  # seconds kept in hand

    def __init__(self):
        self.samples = np.zeros((self.CAPACITY, 2), np.float32)
        self.written = 0
        self.last_write = float("-inf")
        self.position = None  # None while nothing is flowing
        self.idle = 0
        self.fill = 0.0

    def write(self, sound):
        where = np.arange(self.written, self.written + len(sound)) & self.MASK
        self.samples[where] = sound / np.float32(32_768)
        self.written += len(sound)
        self.last_write = time.monotonic()

    def quiet_for(self):
        """Seconds since sound last arrived."""
        return time.monotonic() - self.last_write

    def play(self, first, frames):
        """The next stretch for the timeline. The phone's clock and the Pi's never match exactly,
        so this plays a hair faster or slower to keep the cushion the same."""
        newest = self.written
        target = STREAM_RATE * self.CUSHION
        if self.position is not None and not 0 <= newest - self.position <= STREAM_RATE * 1.5:
            self.position = None
        if self.position is None:
            # Wait for a cushion of fresh sound, then start close behind the newest of it.
            if self.quiet_for() >= 0.5:
                self.idle = newest
            if newest - self.idle < target:
                return silence(first, frames)
            self.position = newest - target
            self.fill = target

        ahead = newest - self.position
        self.fill += (ahead - self.fill) * 0.05
        adjust = min(max((self.fill - target) / STREAM_RATE * 0.05, -0.005), 0.005)
        step = STREAM_RATE / RATE * (1 + adjust)
        if ahead <= frames * step + 4:
            # Ran dry: the phone paused or the network stalled.
            self.position = None
            self.idle = newest
            return silence(first, frames)
        sound = interpolate(self.samples, self.MASK, self.position + np.arange(frames) * step)
        self.position += frames * step
        return sound


class Receiver:
    """Keeps Shairport Sync running and collects what it receives."""

    def __init__(self):
        self.stream = Stream()
        self.problem = None
        self.process = None
        self.quitting = threading.Event()
        threading.Thread(target=self.run, name="css-airplay", daemon=True).start()

    @property
    def ready(self):
        return self.process is not None and self.process.poll() is None

    def run(self):
        failures = 0
        while not self.quitting.is_set():
            started = time.monotonic()
            try:
                self.receive()
            except FileNotFoundError:
                self.problem = "Shairport Sync isn't installed. Run linux/install.sh again."
                return
            except OSError as trouble:
                log.warning("Couldn't start Shairport Sync: %s", trouble)
            failures = 1 if time.monotonic() - started > 60 else failures + 1
            if failures >= 3:
                self.problem = "AirPlay keeps stopping on the Pi. Restart the Pi."
            self.quitting.wait(min(5 * failures, 60))

    def receive(self):
        """Runs Shairport Sync until it ends. Its settings are written afresh each time, because without
        them it would play straight to a speaker under the Pi's own name."""
        settings = Path(os.environ.get("XDG_RUNTIME_DIR") or tempfile.gettempdir(), "css-airplay.conf")
        settings.write_text(SETTINGS)
        with subprocess.Popen(["shairport-sync", "-c", settings], stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE) as self.process:
            self.collect(self.process.stdout.fileno())

    def collect(self, pipe):
        held = b""  # bytes of a frame that has only partly arrived
        while chunk := os.read(pipe, 16_384):
            held += chunk
            whole = len(held) - len(held) % 4
            self.stream.write(np.frombuffer(held[:whole], "<i2").reshape(-1, 2))
            held = held[whole:]

    def stop(self):
        self.quitting.set()
        if self.ready:
            self.process.terminate()
