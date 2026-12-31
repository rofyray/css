# The nearest thing to Raspberry Pi OS (Debian trixie) in Ubuntu: the same Python, PipeWire and Shairport Sync series.
FROM ubuntu:25.10
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    pipewire pipewire-pulse pipewire-alsa libasound2t64 pipewire-bin alsa-utils wireplumber pulseaudio-utils shairport-sync avahi-daemon dbus \
    libglib2.0-bin python3-venv python3-dbusmock
COPY linux/requirements.txt /tmp/linux.txt
COPY Sender/requirements.txt /tmp/sender.txt
RUN python3 -m venv /venv && /venv/bin/pip install --quiet -r /tmp/sender.txt && /venv/bin/pip install --quiet -r /tmp/linux.txt
