"""The sound that is about to be played, and how each speaker reads it.

The timeline is one stereo recording that runs on the system's uptime clock: frame n always
belongs at the same moment. Every speaker works out by itself which frame it should be playing,
so speakers stay together without talking to each other. This is the Mac app's design
(Sources/Audio.swift).
"""

import threading
import time

import numpy as np

RATE = 48_000
CAPACITY = 1 << 19  # frames, about 11 seconds
MASK = CAPACITY - 1

STEREO, LEFT, RIGHT = 0, 1, 2


def interpolate(samples, mask, at):
    """Stereo values between the samples of a ring, at the fractional positions `at`."""
    whole = np.floor(at).astype(np.int64)
    t = (at - whole).astype(np.float32)[:, None]
    a, b, c, d = (samples[(whole + k) & mask] for k in (-1, 0, 1, 2))
    m1, m2 = (c - a) * 0.5, (d - b) * 0.5
    p = 2 * (b - c) + m1 + m2
    q = 3 * (c - b) - 2 * m1 - m2
    return ((p * t + q) * t + m1) * t + b


class Timeline:
    """Written by one thread, read by one thread per speaker."""

    def __init__(self):
        self.samples = np.zeros((CAPACITY, 2), np.float32)
        self.start_ns = time.monotonic_ns()
        self.written = 0
        self.peak = 0.0

    def frame_at(self, ns):
        return (ns - self.start_ns) * RATE / 1e9

    def ns_at(self, frame):
        return self.start_ns + int(frame * 1e9 / RATE)

    def clear(self):
        """Forget the last source, so its tail isn't heard again, and carry on from now."""
        self.samples[:] = 0
        self.written = int(self.frame_at(time.monotonic_ns()))
        self.peak = 0.0

    def append(self, sound):
        where = np.arange(self.written, self.written + len(sound)) & MASK
        self.samples[where] = sound
        self.written += len(sound)
        self.peak = max(float(np.abs(sound).max(initial=0)), self.peak * 0.97)


class Controls:
    """One speaker's settings. The engine sets them and the speaker's thread reads them."""

    def __init__(self):
        self.volume = 0.25
        self.channel = STEREO
        self.delay = 0.0  # seconds between a sound's place on the timeline and the speaker playing it
        # Some speakers doze off in silence, then swallow the next short sound. A soft hiss keeps them awake.
        self.hiss = 0.0
        self.turn = None  # (first frame, frames per turn, index, count) while lining up

    def is_my_turn(self, frame):
        turn = self.turn
        if turn is None:
            return True
        first, length, index, count = turn
        return frame >= first and int((frame - first) // length) % count == index


class Reader:
    """Reads the timeline for one speaker. It glides over the small speed differences between
    clocks, and jumps when it is far off. One thread at a time may call `render`."""

    def __init__(self, timeline, controls, rate):
        self.timeline = timeline
        self.controls = controls
        self.rate = rate
        self.position = None
        self.delay = 0.0
        self.smoothed = 0.0
        self.drift = 0.0
        self.gain = 0.0
        self.noise = np.random.default_rng(1)
        self.stats = {"errorMs": 0.0, "speedPpm": 0, "resyncs": 0, "starved": 0}

    def render(self, frames, ns):
        """The stereo sound for a buffer whose first sample is heard at `ns`, or None if there is none."""
        controls, timeline = self.controls, self.timeline
        delay = controls.delay
        wanted = timeline.frame_at(ns) - delay * RATE
        changed = abs(delay - self.delay) > 0.002
        self.delay = delay
        if self.position is None or changed or abs(wanted - self.position) > RATE * 0.03:
            if self.position is not None:
                self.stats["resyncs"] += 1
            self.position = wanted
            self.smoothed = 0.0
            self.gain = 0.0

        # Near enough: nudge the speed, too little to hear, to cancel clock drift.
        dt = frames / self.rate
        self.smoothed += (wanted - self.position - self.smoothed) * min(1, dt / 0.25)
        error = self.smoothed / RATE
        self.drift = min(max(self.drift + error * dt * 0.05, -0.006), 0.006)
        correction = min(max(error * 0.4 + self.drift, -0.008), 0.008)
        step = RATE / self.rate * (1 + correction)
        self.stats["errorMs"] = round(error * 1000, 2)
        self.stats["speedPpm"] = round(correction * 1e6)

        first = self.position
        self.position += frames * step
        if first < 2 or self.position + 3 >= timeline.written or timeline.written - first > CAPACITY - RATE:
            self.stats["starved"] += 1
            self.gain = 0.0
            return None

        sound = interpolate(timeline.samples, MASK, first + np.arange(frames) * step)
        if controls.channel == LEFT:
            sound[:, 1] = sound[:, 0]
        elif controls.channel == RIGHT:
            sound[:, 0] = sound[:, 1]

        target = controls.volume if controls.is_my_turn(first) else 0.0
        ramp = np.arange(1, frames + 1) / (0.02 * self.rate)
        if target >= self.gain:
            gains = np.minimum(self.gain + ramp, target)
        else:
            gains = np.maximum(self.gain - ramp, target)
        self.gain = float(gains[-1])
        sound *= gains[:, None].astype(np.float32)
        if controls.hiss:
            sound += (self.noise.uniform(-1, 1, (frames, 1)) * controls.hiss * controls.volume * 0.33).astype(np.float32)
        return sound


class Source:
    """Fills the timeline up to the present, on its own thread."""

    BLOCK = 0.01  # seconds

    def __init__(self, timeline, make):
        """`make(first frame, frames)` returns the next stretch of stereo sound."""
        self.timeline = timeline
        self.make = make
        self.running = True
        timeline.clear()
        self.thread = threading.Thread(target=self.fill, name="css-source", daemon=True)
        self.thread.start()

    def fill(self):
        block = int(self.BLOCK * RATE)
        while self.running:
            behind = self.timeline.frame_at(time.monotonic_ns()) - self.timeline.written
            if behind < block:
                time.sleep(self.BLOCK / 2)
            elif behind > RATE:
                self.timeline.clear()  # the computer was asleep or badly held up
            else:
                self.timeline.append(self.make(self.timeline.written, block))

    def stop(self):
        self.running = False
        self.thread.join()


def ticks(first, frames):
    """A short 1 kHz tick once a second, for checking the timing by ear."""
    t = (np.arange(first, first + frames) % RATE) / RATE
    tone = np.where(t < 0.03, np.sin(2 * np.pi * 1000 * t) * np.exp(-t * 180) * 0.8, 0)
    return np.repeat(tone[:, None], 2, axis=1).astype(np.float32)


def silence(_first, frames):
    return np.zeros((frames, 2), np.float32)
