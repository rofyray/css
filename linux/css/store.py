"""CSS's settings, in one file that only this user can read, because it holds pairing keys."""

import json
import os
from pathlib import Path


class Store:
    def __init__(self, folder=None):
        base = os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config"
        self.file = Path(folder or Path(base) / "css") / "settings.json"
        try:
            self.values = json.loads(self.file.read_text())
        except FileNotFoundError:
            self.values = {}

    def get(self, name, default):
        return self.values.setdefault(name, default)

    def save(self):
        self.file.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        fresh = self.file.with_suffix(".new")
        fresh.unlink(missing_ok=True)
        with os.fdopen(os.open(fresh, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as out:
            json.dump(self.values, out, indent=1)
            out.flush()
            os.fsync(out.fileno())  # a Pi is often switched off at the wall
        fresh.replace(self.file)
