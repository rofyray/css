#!/bin/bash
# A made-up AirPlay speaker, "Kitchen". It plays into the sound system that simulate.sh started.
set -e
export XDG_RUNTIME_DIR=/shared
mkdir -p /run/dbus
dbus-daemon --system --fork
avahi-daemon --daemonize --no-chroot --no-drop-root --no-rlimits
cat > /tmp/kitchen.conf <<'END'
general = { name = "Kitchen"; output_backend = "alsa"; ignore_volume_control = "yes"; };
alsa = { output_device = "pipewire:NODE=kitchen"; };
END
until [ -S /shared/pipewire-0 ]; do sleep 0.5; done
sleep 4
exec shairport-sync -c /tmp/kitchen.conf
