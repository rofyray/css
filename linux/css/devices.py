"""Speakers and microphones, reached through PipeWire, the sound system of Raspberry Pi OS.

Sound goes through PipeWire's ALSA plugin, because it can say to within a fraction of a millisecond
when a sample will be heard. The PulseAudio calls, tried first, wander by 10 ms and more.
"""

import ctypes
import json
import os
import subprocess

# If a speaker goes away, its stream must end instead of moving to another speaker,
# and a stream opened just too late must not land on one.
# The plugin reads this when a stream opens.
os.environ["PIPEWIRE_ALSA"] = "{ node.dont-reconnect = true node.dont-fallback = true }"

_alsa = ctypes.CDLL("libasound.so.2")
_alsa.snd_strerror.restype = ctypes.c_char_p
_alsa.snd_pcm_open.argtypes = [ctypes.POINTER(ctypes.c_void_p), ctypes.c_char_p, ctypes.c_int, ctypes.c_int]
_alsa.snd_pcm_set_params.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_uint, ctypes.c_uint,
                                     ctypes.c_int, ctypes.c_uint]
_alsa.snd_pcm_wait.argtypes = [ctypes.c_void_p, ctypes.c_int]
_alsa.snd_pcm_delay.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_long)]
_alsa.snd_pcm_recover.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
_alsa.snd_pcm_start.argtypes = [ctypes.c_void_p]
_alsa.snd_pcm_close.argtypes = [ctypes.c_void_p]
for _call in (_alsa.snd_pcm_writei, _alsa.snd_pcm_readi):
    _call.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_ulong]
    _call.restype = ctypes.c_long

PLAYBACK, CAPTURE = 0, 1
NONBLOCK = 1
FLOAT_LE = 14
INTERLEAVED = 3
PATIENCE_MS = 2000


def _check(result):
    if result < 0:
        raise OSError(-result, _alsa.snd_strerror(result).decode())
    return result


class Stream:
    """32-bit float sound to or from one device. Use it from one thread."""

    def __init__(self, direction, node, rate, channels, buffer_seconds):
        self.move = _alsa.snd_pcm_writei if direction == PLAYBACK else _alsa.snd_pcm_readi
        self.rate = rate
        self.handle = ctypes.c_void_p()
        _check(_alsa.snd_pcm_open(ctypes.byref(self.handle), f'pipewire:NODE="{node}"'.encode(), direction, NONBLOCK))
        try:
            _check(_alsa.snd_pcm_set_params(self.handle, FLOAT_LE, INTERLEAVED, channels, rate, 0,
                                            int(buffer_seconds * 1e6)))
            if direction == CAPTURE:
                _check(_alsa.snd_pcm_start(self.handle))
        except OSError:
            self.close()
            raise

    def latency(self):
        """Seconds from handing over a sample to hearing it, or since the microphone heard the next one to read."""
        frames = ctypes.c_long()
        self.recover(_alsa.snd_pcm_delay(self.handle, ctypes.byref(frames)))
        return frames.value / self.rate

    def transfer(self, sound):
        """Plays all of `sound`, or fills it from the microphone. Waits for as long as that takes."""
        done = 0
        while done < len(sound):
            moved = self.move(self.handle, sound[done:].ctypes.data, len(sound) - done)
            if moved > 0:
                done += moved
            elif moved == -11:  # no room, or nothing to read, just yet
                if self.recover(_alsa.snd_pcm_wait(self.handle, PATIENCE_MS)) == 0:
                    raise OSError("the device stopped responding")
            else:
                self.recover(moved)

    def recover(self, result):
        """Carries on after a dropout. Any other trouble is raised."""
        return _check(_alsa.snd_pcm_recover(self.handle, result, 1)) if result < 0 else result

    def close(self):
        _alsa.snd_pcm_close(self.handle)


class Device:
    """A speaker or microphone that PipeWire knows."""

    def __init__(self, node):
        props = node["info"]["props"]
        self.id = node["id"]
        self.node = props["node.name"]
        self.name = props.get("node.description") or self.node
        self.address = props.get("api.bluez5.address")
        self.uid = "bt:" + self.address if self.address else self.node
        bus = props.get("device.bus", "")
        if self.address:
            self.kind = "Bluetooth"
        elif bus == "usb" or ".usb-" in self.node:
            self.kind = "USB"
        elif "hdmi" in self.node.lower():
            self.kind = "Display"
        else:
            self.kind = "Speaker"


def find():
    """(speakers, microphones), as PipeWire lists them now."""
    listing = subprocess.run(["pw-dump"], capture_output=True, timeout=5, check=True).stdout
    speakers, microphones = [], []
    for node in json.loads(listing):
        kind = ((node.get("info") or {}).get("props") or {}).get("media.class")
        if kind == "Audio/Sink":
            speakers.append(Device(node))
        elif kind in ("Audio/Source", "Audio/Source/Virtual"):
            microphones.append((kind, Device(node)))
    # Real microphones come before ones that other software makes up.
    return speakers, [device for _, device in sorted(microphones, key=lambda item: item[0])]


def full_volume(device):
    """PipeWire starts new speakers well below full volume. CSS has its own volume, so it takes this one out."""
    subprocess.run(["wpctl", "set-mute", str(device.id), "0"], timeout=5, check=False)
    subprocess.run(["wpctl", "set-volume", str(device.id), "1.0"], timeout=5, check=False)
