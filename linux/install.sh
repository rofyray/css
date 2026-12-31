#!/bin/bash
# Installs CSS on a Raspberry Pi with Raspberry Pi OS (Debian trixie, 64-bit). Run it again to update.
set -euo pipefail
folder="$(cd "$(dirname "$0")" && pwd)"
python="$folder/.venv/bin/python"

if [ "$(id -u)" = 0 ]; then
  echo "Run this as your own user, without sudo. It asks for your password when it needs it." >&2
  exit 1
fi
if ! grep -q '^VERSION_CODENAME=trixie' /etc/os-release || [ "$(uname -m)" != aarch64 ]; then
  echo "Careful: CSS is made for the 64-bit Raspberry Pi OS based on Debian trixie, and this is something else." >&2
fi
if [[ "$(uname -r)" =~ ^6\.18\.4[5-9]([^0-9]|$) ]]; then
  echo "This kernel, $(uname -r), keeps restarting some USB Bluetooth adapters, the TP-Link UB500 among them." >&2
  echo "Run 'sudo apt update && sudo apt full-upgrade', reboot, and start this again." >&2
  exit 1
fi

sudo apt-get update
sudo apt-get install -y pipewire pipewire-alsa wireplumber libspa-0.2-bluetooth rtkit bluez firmware-realtek \
  shairport-sync avahi-daemon python3-venv qrencode rfkill
# CSS starts its own Shairport Sync, so the one that starts with the Pi would be in the way.
sudo systemctl disable --now shairport-sync
# Raspberry Pi OS starts with added Bluetooth adapters switched off. This is remembered for each adapter.
sudo rfkill unblock bluetooth
sudo usermod --append --groups bluetooth "$USER"
# Keeps CSS running while nobody is logged in.
sudo loginctl enable-linger "$USER"

python3 -m venv "$folder/.venv"
"$python" -m pip install --quiet --requirement "$folder/../Sender/requirements.txt"
"$python" -m pip install --quiet --requirement "$folder/requirements.txt"

printf '#!/bin/sh\nPYTHONPATH="%s" exec "%s" -m css "$@"\n' "$folder" "$python" | sudo tee /usr/local/bin/css >/dev/null
sudo chmod 755 /usr/local/bin/css
install -D -m 644 "$folder/wireplumber.conf" ~/.config/wireplumber/wireplumber.conf.d/50-css.conf
mkdir -p ~/.config/systemd/user
sed "s|FOLDER|$folder|" "$folder/css.service" > ~/.config/systemd/user/css.service
systemctl --user daemon-reload
systemctl --user enable css

css link
echo "Now restart the Pi with: sudo reboot"
echo "CSS starts with it. Give it a minute, then open the link above. 'css link' shows it again."
