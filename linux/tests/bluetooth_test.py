"""Finds, pairs, reconnects and forgets a made-up Bluetooth speaker, using python-dbusmock's stand-in for BlueZ.

tests/run.sh runs it."""

import subprocess
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from css.bluetooth import Bluetooth, pick_adapter  # noqa: E402

SPEAKER = "11:22:33:44:55:66"
PHONE = "11:22:33:44:55:77"
AUDIO_CLASS = 0x240404
TEMPLATE = str(Path(__file__).with_name("bluez_template.py"))


def dbus(path, method, *arguments):
    subprocess.run(["gdbus", "call", "--system", "--dest", "org.bluez", "--object-path", path, "--method", method,
                    *arguments], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def wait_for(call, *arguments):
    """The (result, problem) that one of Bluetooth's calls hands to its callback."""
    answer, answered = [], threading.Event()

    def done(*result):
        answer.extend(result)
        answered.set()

    call(*arguments, done)
    assert answered.wait(40), "no answer"
    return answer


def test_pick_adapter():
    # A USB adapter takes three speakers before the Pi's own Bluetooth gets one.
    assert pick_adapter([("hci0", False, 0), ("hci1", True, 0)]) == "hci1"
    assert pick_adapter([("hci0", False, 0), ("hci1", True, 2)]) == "hci1"
    assert pick_adapter([("hci0", False, 0), ("hci1", True, 3)]) == "hci0"
    assert pick_adapter([("hci1", True, 3), ("hci2", True, 1)]) == "hci2"


def test_speaker(bluetooth):
    def speaker():
        (_, devices), _ = wait_for(lambda done: bluetooth.start(bluetooth.objects(), done))
        return next((d for d in devices.values() if d["Address"] == SPEAKER), None)

    def settles(ready):
        until = time.monotonic() + 5
        while not ready():
            assert time.monotonic() < until
            time.sleep(0.1)

    def disconnects():
        """The stand-in refuses to disconnect a speaker that isn't connected."""
        try:
            dbus(path, "org.bluez.Device1.Disconnect")
            return True
        except subprocess.CalledProcessError:
            return False

    _, problem = wait_for(bluetooth.search)
    assert problem.startswith("No Bluetooth adapter found"), problem

    dbus("/", "org.bluez.Mock.AddAdapter", "hci0", "Pi")
    dbus("/", "org.bluez.Mock.AddDevice", "hci0", SPEAKER, "Speaker")
    dbus("/", "org.bluez.Mock.AddDevice", "hci0", PHONE, "Phone")
    path = "/org/bluez/hci0/dev_" + SPEAKER.replace(":", "_")
    dbus(path, "org.freedesktop.DBus.Mock.UpdateProperties", "org.bluez.Device1", f"{{'Class': <uint32 {AUDIO_CLASS}>}}")
    found, problem = wait_for(bluetooth.search)
    assert found == {SPEAKER: "Speaker"}, (found, problem)

    _, problem = wait_for(bluetooth.add, SPEAKER)
    assert problem is None, problem
    assert speaker()["Paired"] and speaker()["Trusted"]
    assert disconnects() and not disconnects()
    bluetooth.reconnect(SPEAKER)
    settles(disconnects)

    bluetooth.forget(SPEAKER)
    settles(lambda: speaker() is None)


def main():
    test_pick_adapter()
    mock = subprocess.Popen(["/usr/bin/python3", "-m", "dbusmock", "--system", "--template", TEMPLATE],
                            stdout=subprocess.DEVNULL)
    try:
        time.sleep(2)
        test_speaker(Bluetooth())
    finally:
        mock.terminate()
    print("ok     a Bluetooth speaker is found, paired, reconnected and forgotten")


main()
