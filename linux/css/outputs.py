"""The two ways CSS plays on a speaker: through the Pi's own sound system, or over the network with AirPlay."""

import logging
import threading
import time

import numpy as np

from . import devices, sender
from .timeline import RATE, Reader

log = logging.getLogger(__name__)


class LocalOutput:
    """A Bluetooth, USB or HDMI speaker, played through PipeWire."""

    BLOCK = 960  # frames, 20 ms
    BUFFER = 0.1  # seconds handed over ahead of time
    PRIMING = 15  # blocks of silence first, until the speaker's latency has settled

    def __init__(self, device, timeline, controls):
        self.device = device
        self.reader = Reader(timeline, controls, RATE)
        self.problem = None
        self.latency = 0.0  # the longest seen lately, in seconds
        self.running = True
        self.thread = threading.Thread(target=self.play, name="css-speaker", daemon=True)
        self.thread.start()

    @property
    def ended(self):
        return not self.thread.is_alive()

    @property
    def stats(self):
        return self.reader.stats

    def play(self):
        stream = None
        silence = np.zeros((self.BLOCK, 2), np.float32)
        try:
            devices.full_volume(self.device)
            stream = devices.Stream(devices.PLAYBACK, self.device.node, RATE, 2, self.BUFFER)
            for _ in range(self.PRIMING):
                stream.transfer(silence)
            while self.running:
                latency = stream.latency()
                self.latency = max(latency, self.latency - 0.0005)
                sound = self.reader.render(self.BLOCK, time.monotonic_ns() + int(latency * 1e9))
                stream.transfer(silence if sound is None else sound)
        except OSError as trouble:
            log.warning("%s stopped: %s", self.device.name, trouble)
            self.problem = "This speaker stopped taking sound. Trying again."
        finally:
            if stream:
                stream.close()

    def stop(self):
        self.running = False


class NetworkOutput:
    """An AirPlay speaker. A thread works out the samples that belong at each moment and hands them
    to the sender, which gets them to the speaker in time for that moment."""

    # Seconds from handing a sample to the sender until the speaker plays it: the 1.5 s that AirPlay
    # asks for, and a little kept in hand for the trip through the sender.
    LATENCY = 1.95
    SEND_RATE = 44_100
    BLOCK = 441  # frames, 10 ms

    def __init__(self, name, host, credentials, timeline, controls):
        self.latency = self.LATENCY
        self.reader = Reader(timeline, controls, self.SEND_RATE)
        self.problem = None
        self.host = host
        self.report = {}
        self.running = True
        self.sender = sender.launch()
        self.sender.listen(self.hear)
        start = time.monotonic_ns()
        self.sender.tell(job="play", host=host, name=name, credentials=credentials, now=start,
                         firstPlaysAt=start + int(self.LATENCY * 1e9))
        threading.Thread(target=self.feed, args=(start,), name="css-network-speaker", daemon=True).start()

    @property
    def ended(self):
        return not self.sender.running

    @property
    def stats(self):
        return self.reader.stats | self.report

    def hear(self, event):
        if event is None:
            return
        kind = event.pop("event", None)
        if kind == "error":
            self.problem = event.get("message") or "The AirPlay sender stopped"
        elif kind == "moved":
            self.host = event["host"]
        elif kind == "status":
            self.report |= event
        else:
            self.report["sender"] = kind

    def feed(self, start):
        pipe = self.sender.process.stdin
        silence = bytes(self.BLOCK * 4)
        sent = 0
        try:
            while self.running:
                now = time.monotonic_ns()
                # When this block's first sample is due to be handed over, and when the speaker plays it.
                due = start + sent * 1_000_000_000 // self.SEND_RATE
                heard = due + int(self.LATENCY * 1e9)
                # The timeline holds sound up to about now, and a sample heard at T carries the sound from T - delay.
                if heard + 10_000_000 > now + int((self.reader.controls.delay - 0.03) * 1e9):
                    time.sleep(0.004)
                    continue
                # After a long stall, catch up with silence instead of sound that is too late to play.
                sound = self.reader.render(self.BLOCK, heard) if now - due < 600_000_000 else None
                if sound is None:
                    pipe.write(silence)
                else:
                    pipe.write((np.clip(sound, -1, 1) * 32_767).astype(">i2").tobytes())
                pipe.flush()
                sent += self.BLOCK
        except OSError:
            pass  # the sender has gone, and `ended` says so
        finally:
            # With no more sound coming, the sender hangs up on the speaker and goes.
            try:
                pipe.close()
            except OSError:
                pass

    def stop(self):
        self.running = False
        # The thread may be stuck handing sound to a sender that has stopped taking it.
        last_resort = threading.Timer(4, self.sender.stop)
        last_resort.daemon = True
        last_resort.start()
