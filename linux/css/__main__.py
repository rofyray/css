"""CSS on Linux.

css run     play, and serve the control page (the css service does this)
css link    show the link to the control page, and a code to scan with a phone
"""

import logging
import secrets
import signal
import socket
import subprocess
import sys
import threading

from .store import Store


def access_key(store):
    if "key" not in store.values:
        store.values["key"] = secrets.token_hex(16)
        store.save()
    return store.values["key"]


def show_link():
    from .server import PORT

    link = f"http://{socket.gethostname()}.local:{PORT}/#{access_key(Store())}"
    subprocess.run(["qrencode", "-t", "ANSIUTF8", link], check=False)
    print(f"{link}\nThe phone must be on the same Wi-Fi as the Pi. Anyone with this link can control your speakers.")


def run():
    from .engine import Engine
    from .page import ICON, control_page
    from .server import Server

    logging.basicConfig(level=logging.INFO, format="%(name)s: %(message)s")
    store = Store()
    engine = Engine(store)
    try:
        server = Server(engine, access_key(store), control_page(), ICON.read_bytes())
        signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=server.shutdown).start())
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        engine.shut_down()


def main():
    command = {"run": run, "link": show_link}.get(sys.argv[1] if len(sys.argv) == 2 else "")
    if not command:
        sys.exit(__doc__)
    command()


if __name__ == "__main__":
    main()
