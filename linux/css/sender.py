"""Runs Sender/airplay_sender.py, the program that plays to AirPlay speakers, finds them and pairs with them."""

import json
import logging
import subprocess
import sys
import threading
import time
from pathlib import Path

PROGRAM = Path(__file__).resolve().parents[2] / "Sender" / "airplay_sender.py"
log = logging.getLogger(__name__)

_lock = threading.Lock()
_spare = None


class Sender:
    """One run of the program. It waits for a first line that says what to do."""

    def __init__(self):
        self.process = subprocess.Popen([sys.executable, str(PROGRAM)], stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    @property
    def running(self):
        return self.process.poll() is None

    def tell(self, **line):
        self.process.stdin.write(json.dumps(line).encode() + b"\n")
        self.process.stdin.flush()

    def listen(self, each):
        """Calls `each` with every line the sender writes, then with None when it has gone."""

        def follow():
            for line in self.process.stdout:
                try:
                    event = json.loads(line)
                except ValueError:
                    log.warning("The AirPlay sender said something odd: %r", line)
                    continue
                each(event)
            self.process.wait()
            each(None)

        threading.Thread(target=follow, name="css-sender", daemon=True).start()

    def stop(self):
        if self.running:
            self.process.terminate()


def prepare():
    """Python takes seconds to load the AirPlay library, so one sender is kept waiting, loaded and ready."""
    global _spare
    with _lock:
        if _spare is None or not _spare.running:
            _spare = Sender()


def launch():
    global _spare
    with _lock:
        ready, _spare = _spare, None
    timer = threading.Timer(4, prepare)
    timer.daemon = True
    timer.start()
    return ready if ready and ready.running else Sender()


def stop_spare():
    with _lock:
        if _spare:
            _spare.stop()


def run(job, each):
    sender = launch()
    sender.listen(each)
    sender.tell(**job)
    return sender
