"""Decides what plays where. It owns the sound source, the speakers and their settings."""

import functools
import logging
import subprocess
import threading
import time

from . import align, devices, outputs, sender
from .airplay_in import NAME, Receiver
from .bluetooth import Bluetooth
from .timeline import RATE, Controls, Source, Timeline, silence, ticks

log = logging.getLogger(__name__)

# Seconds from handing over a sample to hearing it, until the speaker's own figure is known.
GUESSED_LATENCY = {"Bluetooth": 0.3}
OTHER_LATENCY = 0.15
RETRY_SECONDS = 8
RECONNECT_SECONDS = 20
LEAVING_SECONDS = 15  # how long a forgotten Bluetooth speaker may still be listed
NEEDS_MICROPHONE = "Plug a USB microphone into the Pi to line up by itself, or set each speaker's timing by ear with Timing test."


def locked(call):
    """Requests, timers and speaker threads all reach the engine, one at a time."""

    @functools.wraps(call)
    def inside(self, *args, **kwargs):
        with self.lock:
            return call(self, *args, **kwargs)

    return inside


class Pairing:
    def __init__(self, name, host):
        self.name, self.host = name, host
        self.step = "starting"  # starting, code, working or failed
        self.message = ""
        self.sender = None

    def fail(self, message=None):
        self.step = "failed"
        self.message = message or f"Pairing with {self.name} stopped. Try again."


class Engine:
    def __init__(self, store, receiver=None, bluetooth=None):
        self.lock = threading.RLock()
        self.store = store
        self.speakers = store.get("speakers", {})  # uid to name, enabled, volume, trimMs, channel
        self.network = store.get("network", {})  # uid of an AirPlay speaker to name, host, credentials
        self.receiver = receiver or Receiver()
        self.bluetooth = bluetooth or Bluetooth()
        self.timeline = Timeline()
        self.mode = None
        self.source = None
        self.alignment = None
        self.align_run = 0
        self.measured = {}
        self.devices = {}
        self.microphones = []
        self.outputs = {}
        self.controls = {}
        self.speaker_problems = {}
        self.retry_after = {}  # when a speaker that failed may be opened again
        self.reconnect_after = {}  # when a missing Bluetooth speaker may be called again
        self.leaving = {}  # speakers just forgotten, until PipeWire drops them too
        self.sound_problem = None
        self.delay = 0.0
        self.found = {}  # host to name, needsCode
        self.searches = 0
        self.has_searched = False
        self.search_problem = None
        self.pairing = None
        # False after the person picks something else while the iPhone is playing, until the iPhone goes quiet.
        self.follows_phone = True
        self.running = True
        self.refresh()
        threading.Thread(target=self.look_around, name="css-engine", daemon=True).start()

    def look_around(self):
        """Speakers and the iPhone's music come and go, so look again regularly."""
        turn = 0
        while self.running:
            time.sleep(0.5)
            turn += 1
            try:
                self.follow_phone()
                if turn % 4 == 0:
                    self.refresh()
            except Exception:  # keep looking, whatever one look ran into
                log.exception("Looking for changes failed")

    # Playing

    @locked
    def choose(self, mode):
        """What the person asked for on the control page."""
        if mode == "align":
            self.align()
            return
        self.follows_phone = False
        if mode in ("test", "airplay"):
            self.start(mode)
        else:
            self.stop()

    @locked
    def follow_phone(self):
        """Starts playing when an iPhone sends music, and stops a while after it ends."""
        quiet = self.receiver.stream.quiet_for()
        if quiet > 2:
            self.follows_phone = True
        if quiet < 0.5 and self.follows_phone and self.mode not in ("airplay", "align"):
            self.start("airplay")
        elif self.mode == "airplay" and quiet > 30:
            self.stop()

    def start(self, mode, make=None):
        """Starts a source. Speakers that are already playing carry on, so their delay stays the same."""
        self.end_source()
        self.source = Source(self.timeline, make or {"test": ticks, "airplay": self.receiver.stream.play}[mode])
        self.mode = mode
        self.refresh()

    def end_source(self):
        self.align_run += 1
        if self.mode == "align":
            self.alignment = None
        for controls in self.controls.values():
            controls.turn = None
        if self.source:
            self.source.stop()
        self.source = None
        self.mode = None

    @locked
    def stop(self):
        self.end_source()
        for uid in list(self.outputs):
            self.drop(uid)

    def shut_down(self):
        self.running = False
        self.stop()
        self.receiver.stop()
        sender.stop_spare()

    def drop(self, uid):
        output = self.outputs.pop(uid, None)
        if output:
            output.stop()

    # Speakers

    @locked
    def update(self, uid, **changes):
        speaker = self.speakers.get(uid)
        if speaker is None:
            return False
        speaker.update(changes)
        speaker["volume"] = min(max(float(speaker["volume"]), 0), 1)
        speaker["trimMs"] = min(max(float(speaker["trimMs"]), -500), 3000)
        self.store.save()
        self.speaker_problems.pop(uid, None)
        self.retry_after.pop(uid, None)
        self.reconnect_after.pop(uid, None)
        self.refresh()
        return True

    def know(self, uid, name):
        """Gives a new speaker its first settings."""
        if uid not in self.speakers:
            self.speakers[uid] = {"name": name, "enabled": False, "volume": 0.5, "trimMs": 0.0, "channel": 0}
            self.store.save()

    @locked
    def refresh(self):
        if not self.look():
            return
        enabled = {uid for uid, speaker in self.speakers.items() if speaker["enabled"]}
        if enabled & self.network.keys():
            sender.prepare()
        if not self.source:
            return

        for uid, output in list(self.outputs.items()):
            self.check(uid, output, enabled)
        now = time.monotonic()
        for uid in enabled:
            if uid.startswith("bt:") and uid not in self.devices and self.reconnect_after.get(uid, 0) < now:
                self.reconnect_after[uid] = now + RECONNECT_SECONDS
                self.bluetooth.reconnect(uid[3:])

        wanted = [uid for uid in enabled if uid in self.devices or uid in self.network]
        if self.mode != "align":  # nothing may move while the microphone listens
            self.set_delay(wanted)
        for uid in wanted:
            self.tune(uid)
            # A speaker switched on in the middle of a line-up would play every other speaker's turn, so it waits.
            if uid not in self.outputs and self.mode != "align" and self.retry_after.get(uid, 0) < now:
                self.open(uid)

    def look(self):
        """Updates the lists of speakers and microphones. False if the sound system doesn't answer."""
        try:
            speakers, self.microphones = devices.find()
        except (OSError, ValueError, subprocess.SubprocessError) as trouble:
            log.warning("Couldn't list the speakers: %s", trouble)
            self.sound_problem = "The Pi's sound system isn't answering. If this stays, restart the Pi."
            return False
        self.sound_problem = None
        now = time.monotonic()
        self.leaving = {uid: until for uid, until in self.leaving.items() if until > now}
        self.devices = {device.uid: device for device in speakers if device.uid not in self.leaving}
        for uid, device in self.devices.items():
            self.know(uid, device.name)
        for uid, speaker in self.network.items():
            self.know(uid, speaker["name"])
        return True

    def check(self, uid, output, enabled):
        """Clears away an output that has ended, or that nobody wants any more."""
        if output.problem:
            self.speaker_problems[uid] = output.problem
        elif not output.ended:
            self.speaker_problems.pop(uid, None)
        if uid in self.network and output.host != self.network[uid]["host"]:
            self.network[uid]["host"] = output.host
            self.store.save()
        # A Bluetooth speaker that reconnects comes back as a new device.
        replaced = uid not in self.network and (uid not in self.devices or self.devices[uid].id != output.device.id)
        if output.ended:
            self.speaker_problems.setdefault(uid, "The connection to this speaker ended. Trying again.")
            self.retry_after[uid] = time.monotonic() + RETRY_SECONDS
        if output.ended or replaced or uid not in enabled:
            self.drop(uid)

    def latency(self, uid):
        if uid in self.network:
            return outputs.NetworkOutput.LATENCY
        guess = GUESSED_LATENCY.get(self.devices[uid].kind, OTHER_LATENCY)
        return max(guess, self.outputs[uid].latency if uid in self.outputs else 0)

    def set_delay(self, wanted):
        """Everyone waits for the slowest speaker."""
        needs = [self.latency(uid) - min(0, self.speakers[uid]["trimMs"] / 1000) for uid in wanted]
        needed = max(needs, default=0) + 0.1
        # Each change makes the speakers jump, so small ones wait.
        if needed > self.delay or needed < self.delay - 0.15:
            self.delay = needed

    def tune(self, uid):
        speaker = self.speakers[uid]
        controls = self.controls.setdefault(uid, Controls())
        controls.volume = speaker["volume"] ** 2  # a square curve makes the slider feel even
        controls.channel = speaker["channel"]
        controls.hiss = 0.16 if self.mode in ("align", "test") else 0.0
        if self.mode != "align":
            controls.delay = self.delay + speaker["trimMs"] / 1000

    def open(self, uid):
        if uid in self.network:
            speaker = self.network[uid]
            try:
                self.outputs[uid] = outputs.NetworkOutput(speaker["name"], speaker["host"], speaker["credentials"],
                                                          self.timeline, self.controls[uid])
            except OSError as trouble:
                log.warning("Couldn't start the AirPlay sender: %s", trouble)
                self.speaker_problems[uid] = "Couldn't start sending to this speaker. Trying again."
                self.retry_after[uid] = time.monotonic() + RETRY_SECONDS
        else:
            self.outputs[uid] = outputs.LocalOutput(self.devices[uid], self.timeline, self.controls[uid])

    # Lining up

    def align(self):
        """Plays a short sound on each speaker in turn, listens with a microphone, and sets each
        speaker's timing so that they all arrive together."""
        if self.mode == "align":
            return
        if not any(s["enabled"] and (uid in self.devices or uid in self.network) for uid, s in self.speakers.items()):
            self.alignment = "Turn on at least one speaker first."
            return
        # A Bluetooth speaker's microphone would drop that speaker to call quality.
        microphones = [m for m in self.microphones if m.kind != "Bluetooth"]
        if not microphones:
            self.alignment = NEEDS_MICROPHONE
            return
        return_to = self.mode if self.mode in ("airplay", "test") else None
        if not self.outputs:
            self.start("test", silence)  # opens the speakers
        uids = sorted(self.outputs)
        if not uids:
            self.stop()
            self.alignment = "No speaker is ready yet. Try again in a few seconds."
            return
        turns = align.Turns(any(uid in self.network for uid in uids))
        self.end_source()
        first_turn = int(self.timeline.frame_at(time.monotonic_ns()) + turns.lead * RATE)
        slot = int(turns.slot * RATE)
        recorder = align.Recorder(microphones[0])
        self.start("align", align.tones(first_turn, turns.slot))
        for index, uid in enumerate(uids):
            self.controls[uid].turn = (first_turn - int(0.2 * RATE), slot, index, len(uids))
        count = len(uids) * align.ROUNDS
        seconds = turns.lead + count * turns.slot + self.delay + 1.5
        self.alignment = (f"Listening to each speaker in turn. Keep the room quiet for about {round(seconds)} seconds. "
                          "The soft hiss keeps the speakers awake.")
        threading.Thread(target=self.listen, args=(recorder, uids, turns, first_turn, seconds, self.align_run, return_to),
                         name="css-align", daemon=True).start()

    def listen(self, recorder, uids, turns, first_turn, seconds, run, return_to):
        until = time.monotonic() + seconds
        while time.monotonic() < until and run == self.align_run:
            time.sleep(0.1)
        sound = recorder.stop()
        with self.lock:
            if run != self.align_run:
                return
            lags = {uid: [] for uid in uids if uid in self.controls}  # one may have been forgotten since
            for turn in range(len(uids) * align.ROUNDS):
                uid = uids[turn % len(uids)]
                if uid not in lags:
                    continue
                due = self.timeline.ns_at(first_turn + turn * int(turns.slot * RATE)) + self.controls[uid].delay * 1e9
                lag = align.find(sound, RATE, recorder.seconds_at(due), turns)
                if lag is not None:
                    lags[uid].append(lag)
            self.finish_align(lags, silent=not sound.any(), return_to=return_to)

    def finish_align(self, lags, silent, return_to):
        self.measured = {uid: [round(lag * 1000, 1) for lag in values] for uid, values in lags.items()}
        late = {uid: align.settle(values) for uid, values in lags.items()}
        heard = {uid: lag for uid, lag in late.items() if lag is not None}
        # The latest speaker sets the pace for the rest. The measured lag leaves the current trim out,
        # so the new trim replaces it.
        if len(heard) > 1:
            latest = max(heard.values())
            for uid, lag in heard.items():
                self.speakers[uid]["trimMs"] = float(round((latest - lag) * 1000))
            self.store.save()
        if return_to:
            self.start(return_to)
        else:
            self.stop()
        if late:
            self.alignment = align.verdict(late, silent, lambda uid: self.speakers[uid]["name"])

    # Finding and pairing speakers

    @locked
    def search(self):
        """Looks for AirPlay speakers on the network and for Bluetooth speakers nearby."""
        if self.searches:
            return
        self.found = {}
        self.search_problem = None
        self.searches = 1
        try:
            sender.run({"job": "scan", "skip": NAME}, self.found_airplay)
            self.searches += 1
        except OSError as trouble:
            log.warning("Couldn't start the AirPlay sender: %s", trouble)
            self.search_problem = "Couldn't look for AirPlay speakers. Try again."
        self.bluetooth.search(self.found_bluetooth)

    @locked
    def found_airplay(self, event):
        if event is None:
            self.searched()
        elif event["event"] == "found":
            self.found[event["host"]] = {"name": event["name"], "needsCode": event["needsCode"]}
        elif event["event"] == "error":
            self.search_problem = event["message"]

    @locked
    def found_bluetooth(self, result, problem):
        for address, name in (result or {}).items():
            self.found["bt:" + address] = {"name": name, "needsCode": False}
        if problem:
            self.search_problem = f"Couldn't look for Bluetooth speakers. {problem}"
        self.searched()

    def searched(self):
        self.searches -= 1
        self.has_searched = True

    @locked
    def pair(self, host):
        target = self.found.get(host)
        if not target:
            return
        self.cancel_pairing()
        self.search_problem = None
        if host.startswith("bt:"):
            attempt = self.pairing = Pairing(target["name"], host)
            self.bluetooth.add(host[3:], functools.partial(self.paired_bluetooth, attempt))
        elif target["needsCode"]:
            attempt = self.pairing = Pairing(target["name"], host)
            try:
                attempt.sender = sender.run({"job": "pair", "host": host}, functools.partial(self.pairing_event, attempt))
            except OSError:
                attempt.fail()
        else:
            self.add_network(target["name"], host, "")

    @locked
    def paired_bluetooth(self, attempt, _result, problem):
        if self.pairing is not attempt:
            return
        if problem:
            attempt.fail(f"Couldn't connect to {attempt.name}. Put it in pairing mode near the Pi, then try again.")
            return
        self.pairing = None
        self.join_in(attempt.host, attempt.name)

    @locked
    def pairing_event(self, attempt, event):
        if self.pairing is not attempt:
            return
        if event is None:
            if attempt.step != "failed":
                attempt.fail()
        elif event["event"] == "code":
            attempt.step = "code"
        elif event["event"] == "paired":
            self.pairing = None
            self.add_network(attempt.name, attempt.host, event["credentials"])
        elif event["event"] == "error":
            attempt.fail(event["message"])

    @locked
    def enter_code(self, code):
        attempt = self.pairing
        digits = "".join(c for c in code if c in "0123456789")
        if not attempt or attempt.step != "code" or not digits:
            return
        attempt.step = "working"
        try:
            attempt.sender.tell(pin=digits)
        except OSError:
            attempt.fail()

    @locked
    def cancel_pairing(self):
        attempt, self.pairing = self.pairing, None
        if attempt and attempt.sender:
            attempt.sender.stop()

    def add_network(self, name, host, credentials):
        uid = "airplay:" + name
        self.network[uid] = {"name": name, "host": host, "credentials": credentials}
        self.drop(uid)
        self.join_in(uid, name)

    def join_in(self, uid, name):
        """The person has just picked this speaker, so it is switched on straight away."""
        self.found = {host: item for host, item in self.found.items() if item["name"] != name}
        self.leaving.pop(uid, None)
        self.know(uid, name)
        self.update(uid, enabled=True)

    @locked
    def forget(self, uid):
        """Takes a speaker out of CSS and throws its pairing away."""
        if uid.startswith("bt:"):
            self.bluetooth.forget(uid[3:])
            self.leaving[uid] = time.monotonic() + LEAVING_SECONDS
            self.devices.pop(uid, None)
        elif uid not in self.network:
            return
        self.drop(uid)
        for table in (self.network, self.speakers, self.controls, self.speaker_problems, self.retry_after,
                      self.reconnect_after):
            table.pop(uid, None)
        self.store.save()

    # What the control page shows

    def describe(self, uid, speaker):
        device = self.devices.get(uid)
        is_network = uid in self.network
        is_bluetooth = uid.startswith("bt:")
        output = self.outputs.get(uid)
        item = dict(speaker, uid=uid, connected=bool(device) or is_network, playing=output is not None,
                    kind="AirPlay" if is_network else "Bluetooth" if is_bluetooth else device.kind if device else "",
                    network=is_network or is_bluetooth)
        if output:
            item["stats"] = output.stats
            item["latencyMs"] = round(output.latency * 1000)
        if uid in self.measured:
            item["measuredMs"] = self.measured[uid]
        if uid in self.speaker_problems:
            item["problem"] = self.speaker_problems[uid]
        return item

    @locked
    def state(self):
        listed = [self.describe(uid, speaker) for uid, speaker in self.speakers.items()
                  if uid in self.devices or uid in self.network or uid.startswith("bt:") or speaker["enabled"]]
        finding = {
            "searching": self.searches > 0,
            "searched": self.has_searched,
            "found": [dict(item, host=host) for host, item in self.found.items()
                      if host not in self.speakers and "airplay:" + item["name"] not in self.network],
        }
        if self.search_problem:
            finding["problem"] = self.search_problem
        if self.pairing:
            finding["pairing"] = {"name": self.pairing.name, "step": self.pairing.step, "message": self.pairing.message}
        state = {
            "mode": self.mode or "off",
            "speakers": sorted(listed, key=lambda item: (item["name"], item["uid"])),
            "level": self.timeline.peak if self.source else 0,
            "delayMs": round(self.delay * 1000),
            "airplay": {"name": NAME, "ready": self.receiver.ready, "receiving": self.receiver.stream.quiet_for() < 0.5},
            "network": finding,
        }
        problem = self.sound_problem or (None if self.receiver.ready else self.receiver.problem)
        if problem:
            state["problem"] = problem
        if self.alignment:
            state["alignment"] = self.alignment
        return state
