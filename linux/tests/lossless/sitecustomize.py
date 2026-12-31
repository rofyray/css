"""For the tests only. Makes pyatv send Apple Lossless, as iPhones do. Shairport Sync 4 takes nothing else,
and pyatv sends plain samples, which Apple TVs take too. Python loads this file when it is on PYTHONPATH."""

from pyatv.protocols.raop.protocols.airplayv1 import AirPlayV1
from pyatv.support import rtsp

rtsp.ANNOUNCE_PAYLOAD = rtsp.ANNOUNCE_PAYLOAD.replace("L16/44100/2", "AppleLossless")
send_plain = AirPlayV1.send_audio_packet


def lossless(sound):
    """An Apple Lossless frame that holds the samples as they are: a header, the samples and an end mark."""
    header = 0b001_0000_000000000000_1_00_1  # stereo, says its length, not compressed
    bits = (header << 32 | len(sound) // 4) << len(sound) * 8 | int.from_bytes(sound, "big")
    length = 23 + 32 + len(sound) * 8 + 3
    spare = -length % 8
    return ((bits << 3 | 0b111) << spare).to_bytes((length + spare) // 8, "big")


async def send_audio_packet(self, transport, rtp_header, audio):
    return await send_plain(self, transport, rtp_header, lossless(audio))


AirPlayV1.send_audio_packet = send_audio_packet
