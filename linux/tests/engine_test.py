"""Checks how the engine copes when speakers come, go and fail, with nothing real attached. tests/run.sh runs it."""

import sys
import time
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from css import align, devices, engine, outputs  # noqa: E402
from css.airplay_in import Stream  # noqa: E402

SPEAKER = "bt:AA:BB:CC:DD:EE:FF"


class SilentOutput:
    """A speaker that takes everything and plays nothing."""

    latency, problem, ended, stats = 0.1, None, False, {}

    def __init__(self, device, _timeline, _controls):
        self.device = device

    def stop(self):
        self.ended = True


class DeafRecorder:
    def __init__(self, _microphone):
        pass

    def stop(self):
        return np.zeros(0, np.float32)

    def seconds_at(self, _ns):
        return -1.0


class Memory(dict):
    get = dict.setdefault

    def save(self):
        pass


def make_engine(present):
    """An engine with one enabled Bluetooth speaker. `present` holds the devices that PipeWire lists."""
    settings = {"name": "Speaker", "enabled": True, "volume": 0.5, "trimMs": 0.0, "channel": 0}
    receiver = SimpleNamespace(stream=Stream(), ready=True, problem=None, stop=lambda: None)
    find = mock.patch.object(devices, "find", lambda: (list(present), [SimpleNamespace(kind="USB")]))
    find.start()
    return engine.Engine(Memory(speakers={SPEAKER: settings}), receiver, mock.Mock())


def device(number=1):
    return SimpleNamespace(uid=SPEAKER, id=number, name="Speaker", kind="Bluetooth")


def wait_until(ready, seconds=5):
    until = time.monotonic() + seconds
    while not ready():
        assert time.monotonic() < until, "took too long"
        time.sleep(0.05)


def test_line_up_without_an_open_speaker():
    css = make_engine([device()])
    css.retry_after[SPEAKER] = time.monotonic() + 60
    css.choose("align")
    assert css.mode is None and "No speaker is ready" in css.alignment
    css.shut_down()


def test_forgetting_during_a_line_up():
    present = [device()]
    css = make_engine(present)
    with mock.patch.object(align, "ROUNDS", 0):
        css.choose("align")
        assert css.mode == "align"
        css.forget(SPEAKER)
        css.refresh()
        assert SPEAKER not in css.speakers, "it came back while PipeWire still listed it"
        wait_until(lambda: css.mode is None, 10)
    css.shut_down()


def test_stopping_a_line_up_clears_its_message():
    css = make_engine([device()])
    css.choose("align")
    css.choose("off")
    assert css.mode is None and css.alignment is None
    css.shut_down()


def test_a_speaker_that_comes_back_plays_at_once():
    present = [device()]
    css = make_engine(present)
    css.choose("test")
    assert SPEAKER in css.outputs
    present.clear()
    css.refresh()
    assert SPEAKER not in css.outputs
    css.bluetooth.reconnect.assert_called_once_with(SPEAKER[3:])
    present.append(device(2))
    css.refresh()
    assert SPEAKER in css.outputs
    css.shut_down()


def test_a_passing_sound_system_problem_goes_away():
    css = make_engine([device()])
    with mock.patch.object(devices, "find", side_effect=OSError("busy")):
        css.refresh()
        assert "isn't answering" in css.state()["problem"]
    css.refresh()
    assert "problem" not in css.state()
    css.shut_down()


def test_a_gap_in_the_recording_leaves_the_timing_right():
    recorder = align.Recorder.__new__(align.Recorder)
    block = int(recorder.BLOCK * 1e9 / align.RATE)
    recorder.heard = [index * block + (60_000_000 if index >= 10 else 0) for index in range(20)]
    assert abs(recorder.seconds_at(recorder.heard[15]) - 15 * recorder.BLOCK / align.RATE) < 1e-6


def main():
    with mock.patch.object(outputs, "LocalOutput", SilentOutput), mock.patch.object(align, "Recorder", DeafRecorder):
        tests = [test for name, test in globals().items()
                 if name.startswith("test_") and name != "test_a_gap_in_the_recording_leaves_the_timing_right"]
        for test in tests:
            test()
            print("ok    ", test.__name__[5:].replace("_", " "))
    test_a_gap_in_the_recording_leaves_the_timing_right()
    print("ok     a gap in the recording leaves the timing right")


main()
