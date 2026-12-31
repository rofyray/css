#!/bin/bash
# Starts a sound system with made-up speakers that are 60, 210 and 40 ms late, and a made-up
# microphone that hears them. Then runs the command it is given. Meant for a container: see run.sh.
set -e
export XDG_RUNTIME_DIR=/shared XDG_CONFIG_HOME=/tmp/config
export PYTHONPATH=/css/linux/tests/lossless
mkdir -p $XDG_RUNTIME_DIR /run/dbus
dbus-daemon --system --fork
avahi-daemon --daemonize --no-chroot --no-drop-root --no-rlimits
export DBUS_SESSION_BUS_ADDRESS=$(dbus-daemon --session --fork --print-address)
for program in pipewire wireplumber pipewire-pulse; do $program 2>"/tmp/$program.log" & sleep 1; done
for sink in near far kitchen room; do
  pactl load-module module-null-sink sink_name=$sink "sink_properties=node.description=$sink" >/dev/null
done
pactl load-module module-remap-source master=room.monitor source_name=mic >/dev/null
# A filter's delay isn't reported to PipeWire, just as a Bluetooth speaker doesn't own up to its real one.
hear() {
  cat > "/tmp/hear-$1.conf" <<END
context.spa-libs = { audio.convert.* = audioconvert/libspa-audioconvert  support.* = support/libspa-support }
context.modules = [
  { name = libpipewire-module-protocol-native }
  { name = libpipewire-module-client-node }
  { name = libpipewire-module-adapter }
  { name = libpipewire-module-filter-chain args = {
    audio.channels = 2  audio.position = [ FL FR ]
    filter.graph = { nodes = [
      { type = builtin label = delay name = air config = { "max-delay" = 1 } control = { "Delay (s)" = $2 } }
    ] }
    capture.props = { node.name = "hear.$1" target.object = "$1" stream.capture.sink = true }
    playback.props = { node.name = "heard.$1" target.object = "room" }
  } }
]
END
  pipewire -c "/tmp/hear-$1.conf" 2>"/tmp/hear-$1.log" &
}
hear near 0.060
hear far 0.210
hear kitchen 0.040
sleep 2
"$@"
