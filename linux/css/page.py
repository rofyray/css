"""The control page. The Mac app and the Pi share one page, kept in Sources/Page.swift.
Here it is taken out of that file and reworded where it speaks of a Mac."""

from pathlib import Path

REPOSITORY = Path(__file__).resolve().parents[2]
SOURCE = REPOSITORY / "Sources" / "Page.swift"
ICON = REPOSITORY / "Art" / "phone-icon.png"

CHANGES = [
    ("Connecting to your Mac", "Connecting to your Pi"),
    ("Add an AirPlay speaker", "Add a speaker"),
    ("Can't reach your Mac. Check that it's awake", "Can't reach your Pi. Check that it's on"),
    ("Apple TVs, HomePods and other AirPlay speakers on your Wi-Fi show up here. "
     "Bluetooth speakers connect to the Mac and appear in CSS by themselves.",
     "AirPlay speakers on your Wi-Fi and Bluetooth speakers nearby show up here. "
     "Put a Bluetooth speaker in pairing mode first."),
    ("No new AirPlay speakers found. Check that the speaker is on and on the same Wi-Fi.",
     "No new speakers found. Check that an AirPlay speaker is on and on the same Wi-Fi, "
     "and that a Bluetooth speaker is in pairing mode."),
    ("'Asking '+pr.name+' to show a code'", "'Connecting to '+pr.name"),
    # The Pi has no sound of its own to share, so that button goes.
    ('<button class="pill" id="play">Mac sound</button>', '<button id="play" hidden></button>'),
    ("grid-template-columns:1fr 1fr 1fr 50px", "grid-template-columns:1fr 1fr 50px"),
    ("'Your Mac is using '+st.bluetoothMic+' as its microphone, which lowers its sound quality. "
     "On the Mac, go to System Settings, Sound, Input and pick another microphone.'", "''"),
]


def control_page():
    page = SOURCE.read_text(encoding="utf-8").split('#"""\n', 1)[1].rsplit('\n"""#', 1)[0]
    for old, new in CHANGES:
        if old not in page:
            raise ValueError(f"Sources/Page.swift has changed, and linux/css/page.py must follow: {old!r} is gone")
        page = page.replace(old, new)
    return page
