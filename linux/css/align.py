"""Lining up: each speaker plays a short rising tone in turn, and a microphone hears how late it is."""

import bisect
import logging
import threading
import time

import numpy as np

from . import devices
from .timeline import RATE

log = logging.getLogger(__name__)

LENGTH = 0.12  # seconds
ROUNDS = 3


class Turns:
    """How long each turn takes. A speaker that plays seconds late (AirPlay) needs more room."""

    def __init__(self, patient):
        self.slot = 3.0 if patient else 1.5
        self.lead = 4.0 if patient else 2.5  # before the first turn, while speakers wake up and settle
        self.before = 0.3 if patient else 0.1
        self.after = 2.4 if patient else 1.2


def sweep(rate, quadrature=False):
    """A rising tone from 700 Hz to 6 kHz. `quadrature` shifts it a quarter turn."""
    t = np.arange(int(LENGTH * rate)) / rate
    phase = 2 * np.pi * (700 * t + (6000 - 700) * t * t / (2 * LENGTH))
    return (np.cos(phase) if quadrature else np.sin(phase)) * (0.5 - 0.5 * np.cos(2 * np.pi * t / LENGTH))


def tones(first_turn, slot):
    """A sound source that plays the tone at the start of every turn."""
    length = int(slot * RATE)
    turn = np.zeros((length, 2), np.float32)
    turn[: int(LENGTH * RATE)] = (sweep(RATE) * 0.7)[:, None]

    def make(first, frames):
        since = np.arange(first, first + frames) - first_turn
        return np.where((since >= 0)[:, None], turn[since % length], 0).astype(np.float32)

    return make


def find(sound, rate, expected, turns):
    """Seconds from `expected` to where the tone starts in the recording, or None if it can't be heard."""
    size = int(LENGTH * rate)
    first = int((expected - turns.before) * rate)
    count = int((turns.before + turns.after) * rate)
    if first < 0 or first + count + size > len(sound):
        return None
    piece = sound[first : first + count + size - 1]
    padded = 1 << (len(piece) + size).bit_length()
    spectrum = np.fft.rfft(piece, padded)
    strength = np.zeros(count)
    for quadrature in (False, True):
        match = np.fft.irfft(spectrum * np.conj(np.fft.rfft(sweep(rate, quadrature), padded)), padded)
        strength += match[:count] ** 2
    strength = np.sqrt(strength)

    peak = strength.max()
    # It has to stand well clear of the room's usual noise.
    if peak <= 8 * max(np.median(strength), 1e-12):
        return None
    # Echoes can be louder than the direct sound, so take the first strong arrival.
    at = int(np.argmax(strength > peak * 0.6))
    while at + 1 < count and strength[at + 1] > strength[at]:
        at += 1
    return at / rate - turns.before


def settle(lags):
    """The middle of several measurements, if enough of them agree."""
    if len(lags) < 2:
        return None
    middle = sorted(lags)[len(lags) // 2]
    close = [lag for lag in lags if abs(lag - middle) < 0.015]
    return sum(close) / len(close) if len(close) >= 2 else None


class Recorder:
    """Records a microphone for a few seconds, in memory only."""

    BLOCK = 480

    def __init__(self, microphone):
        self.microphone = microphone
        self.blocks = []
        self.heard = []  # when each block's first sample was heard
        self.running = True
        self.thread = threading.Thread(target=self.record, name="css-microphone", daemon=True)
        self.thread.start()

    def record(self):
        stream = None
        try:
            devices.full_volume(self.microphone)
            stream = devices.Stream(devices.CAPTURE, self.microphone.node, RATE, 1, 0.5)
            while self.running:
                block = np.zeros(self.BLOCK, np.float32)
                stream.transfer(block)
                self.heard.append(time.monotonic_ns() - int((stream.latency() + self.BLOCK / RATE) * 1e9))
                self.blocks.append(block)
        except OSError as trouble:
            log.warning("The microphone stopped: %s", trouble)  # what was recorded so far is still good
        finally:
            if stream:
                stream.close()

    def stop(self):
        """Ends the recording and returns it."""
        self.running = False
        self.thread.join(timeout=3)
        return np.concatenate(self.blocks) if self.blocks else np.zeros(0, np.float32)

    def seconds_at(self, ns):
        """Where a moment falls in the recording. Going by the block it falls in keeps this right
        when the microphone has skipped a stretch earlier on."""
        block = bisect.bisect_right(self.heard, ns) - 1
        return block * self.BLOCK / RATE + (ns - self.heard[block]) / 1e9 if block >= 0 else -1.0


def verdict(late, silent, name):
    """What to tell the person. `late` maps each speaker to how late it is, or None if it wasn't heard."""
    heard = [uid for uid, lag in late.items() if lag is not None]
    missing = " or ".join(name(uid) for uid in late if uid not in heard)
    if silent:
        return ("The microphone picked up nothing at all. Check that it isn't muted, "
                "unplug it and plug it back in, then try again.")
    if missing:
        others = " The other speakers are lined up." if len(heard) > 1 else ""
        return f"Couldn't clearly hear {missing}. Check that it's turned up, then try again.{others}"
    return f"All {len(heard)} speakers are lined up." if len(heard) > 1 else f"{name(heard[0])} can be heard."
