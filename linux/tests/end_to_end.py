"""Runs CSS against the made-up speakers of simulate.sh, through its web page's own API.

tests/run.sh sets it all up.
"""

import asyncio
import json
import os
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
import wave
from pathlib import Path

import numpy as np
import pyatv
from pyatv.const import Protocol

LINUX = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(LINUX))

from css.timeline import RATE, ticks  # noqa: E402
HOST = socket.gethostbyname(socket.gethostname())
SETTINGS = Path(os.environ["XDG_CONFIG_HOME"], "css/settings.json")
KITCHEN = "airplay:Kitchen"


def call(path, body=None, key=None):
    request = urllib.request.Request(f"http://127.0.0.1:8787/api/{path}", json.dumps(body).encode() if body else None,
                                     {"X-Key": key or json.loads(SETTINGS.read_text())["key"]})
    with urllib.request.urlopen(request, timeout=10) as answer:
        return json.load(answer)


def wait(what, ready, seconds):
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        state = call("state")
        if ready(state):
            return state
        time.sleep(0.3)
    sys.exit(f"FAILED waiting for {what}: {json.dumps(call('state'), indent=1)}")


def passed(what, ok, detail=""):
    print("ok    " if ok else "FAILED", what, detail, flush=True)
    if not ok:
        sys.exit(1)


def speaker(state, uid):
    return next(s for s in state["speakers"] if s["uid"] == uid)


def line_up():
    call("mode", {"mode": "align"})
    wait("the line-up to start", lambda s: s["mode"] == "align", 5)
    state = wait("the line-up to end", lambda s: s["mode"] != "align", 60)
    lags = {s["uid"]: s["measuredMs"] for s in state["speakers"] if "measuredMs" in s}
    print("      ", state["alignment"], lags)
    return {uid: speaker(state, uid)["trimMs"] for uid in lags}


def heard_apart(uids):
    """Listens to the ticking of the timing test on one speaker after the other, without CSS's own
    line-up code, and returns how many milliseconds apart their ticks reach the microphone."""
    call("mode", {"mode": "test"})
    time.sleep(6)
    seconds = 4
    recorder = subprocess.Popen(["arecord", "-q", "-D", "pipewire:NODE=mic", "-f", "S16_LE", "-r", str(RATE), "-c", "1",
                                 "-t", "raw", "-d", str(seconds * len(uids))], stdout=subprocess.PIPE)
    for chosen in uids:
        for uid in uids:
            call("speaker", {"uid": uid, "volume": 0.9 if uid == chosen else 0})
        time.sleep(seconds)
    sound = np.frombuffer(recorder.communicate()[0], "<i2").astype(float)
    tick = ticks(0, int(0.03 * RATE))[:, 0]
    at = []
    for index in range(len(uids)):
        # The last two seconds of a speaker's turn, when only its own sound is still in the air.
        end = (index + 1) * seconds * RATE - RATE // 2
        match = np.abs(np.correlate(sound[end - RATE - len(tick) + 1 : end], tick, "valid"))
        at.append(int(np.argmax(match)))
    for uid in uids:
        call("speaker", {"uid": uid, "volume": 0.9})
    return [round(((a - at[0] + RATE / 2) % RATE - RATE / 2) * 1000 / RATE, 1) for a in at]


async def play_from_phone():
    """Sends a tone to CSS the way an iPhone does."""
    t = np.arange(44_100 * 8) / 44_100
    tone = (np.sin(2 * np.pi * 440 * t) * 12_000).astype("<i2")
    with wave.open("/tmp/tone.wav", "wb") as file:
        file.setparams((2, 2, 44_100, 0, "NONE", ""))
        file.writeframes(np.repeat(tone, 2).tobytes())
    loop = asyncio.get_running_loop()
    config = (await pyatv.scan(loop, hosts=[HOST], timeout=5))[0]
    phone = await pyatv.connect(config, loop, protocol=Protocol.RAOP)
    await phone.audio.set_volume(100)
    playing = asyncio.create_task(phone.stream.stream_file("/tmp/tone.wav"))
    await asyncio.sleep(5)
    state = await asyncio.to_thread(call, "state")
    await playing
    await asyncio.gather(*phone.close())
    return state


def main():
    css = subprocess.Popen([sys.executable, "-m", "css", "run"], cwd=LINUX)
    try:
        time.sleep(2)
        wait("AirPlay to be ready", lambda s: s["airplay"]["ready"], 10)
        try:
            call("state", key="wrong")
            passed("a wrong key is refused", False)
        except urllib.error.HTTPError as refusal:
            passed("a wrong key is refused", refusal.code == 403)
        with urllib.request.urlopen("http://127.0.0.1:8787/icon.png", timeout=10) as icon:
            passed("the page's icon needs no key", icon.read(4) == b"\x89PNG")

        for uid in ("near", "far"):
            call("speaker", {"uid": uid, "enabled": True, "volume": 0.9})
        trims = line_up()
        passed("near is held back, because far is later", trims["near"] > 100 and trims["far"] == 0, trims)
        apart = heard_apart(["near", "far"])
        passed("both are then heard at the same moment", max(map(abs, apart)) <= 2, f"{apart} ms")

        state = asyncio.run(play_from_phone())
        passed("music from a phone starts by itself", state["mode"] == "airplay" and state["level"] > 0.2, state["level"])
        passed("it plays on both speakers", sum(s["playing"] for s in state["speakers"]) == 2)
        call("mode", {"mode": "off"})

        call("airplay", {"action": "search"})
        state = wait("the search", lambda s: not s["network"]["searching"], 40)
        found = {item["name"]: item["host"] for item in state["network"]["found"]}
        passed("the search finds the AirPlay speaker, and not CSS itself", list(found) == ["Kitchen"], found)
        call("airplay", {"action": "pair", "host": found["Kitchen"]})
        call("speaker", {"uid": KITCHEN, "volume": 0.9})
        call("mode", {"mode": "test"})
        state = wait("the AirPlay speaker to play", lambda s: speaker(s, KITCHEN).get("stats", {}).get("missedMs") is not None, 25)
        time.sleep(4)
        trims = line_up()
        passed("an AirPlay speaker lines up with the others", len(trims) == 3 and max(trims.values()) < 400, trims)
        apart = heard_apart(["near", "far", KITCHEN])
        passed("all three are then heard at the same moment", max(map(abs, apart)) <= 5, f"{apart} ms")
        state = call("state")
        for s in state["speakers"]:
            if "stats" in s:
                print("      ", s["name"], s["stats"])
        subprocess.run(["pactl", "unload-module", "module-null-sink"], check=True)
        time.sleep(4)
        state = call("state")
        passed("speakers that vanish are let go", not any(s["playing"] for s in state["speakers"] if s["uid"] in ("near", "far")))
    finally:
        css.terminate()
        passed("CSS quits when told to", css.wait(timeout=10) == 0)


main()
