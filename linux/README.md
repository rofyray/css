# CSS on a Raspberry Pi 5

A Raspberry Pi 5 can take the Mac's place. It shows up in your iPhone's AirPlay list as "CSS" and plays the music on your Bluetooth, USB, HDMI and AirPlay speakers together.

> **This version hasn't run on a real Pi yet.** It works in tests with simulated speakers, a simulated iPhone and a stand-in for Bluetooth. How it copes with real Bluetooth speakers is still unknown. If you try it, please [open an issue](https://github.com/rofyray/css/issues) and say what happened.

## What you need

- A Raspberry Pi 5 with its power supply and a microSD card.
- A USB Bluetooth adapter if you have more than one Bluetooth speaker. [Another project](https://trudenboy.github.io/sendspin-bt-bridge/bluetooth-adapters/) that plays to Bluetooth speakers reports that the Pi's own Bluetooth carries one speaker at a time, and a USB adapter two or three. It recommends the TP-Link UB500.
- A USB microphone, or a webcam that has one, if you want CSS to line up the speakers by itself. Without one you set the timing by ear.

## Set it up

1. Install [Raspberry Pi Imager](https://www.raspberrypi.com/software/) on any computer. Write **Raspberry Pi OS Lite (64-bit)** to the card. In its settings, choose a name and password, enter your Wi-Fi details and turn on SSH.

2. Put the card in the Pi, plug in the Bluetooth adapter and microphone, and switch it on. From your computer, connect to it with the names you chose:

   ```
   ssh yourname@raspberrypi.local
   ```

3. Bring the Pi up to date and restart it:

   ```
   sudo apt update && sudo apt full-upgrade -y && sudo reboot
   ```

4. Connect again and install CSS:

   ```
   sudo apt install -y git
   git clone https://github.com/rofyray/css.git
   css/linux/install.sh
   ```

   It ends by showing a link and a code to scan with your phone.

5. Restart the Pi with `sudo reboot`. Wait a minute, then open the link. Your phone has to be on the same Wi-Fi.

Anyone who has the link can control your speakers, and anyone on your Wi-Fi can play to CSS over AirPlay. To see it again, run `css link` on the Pi.

## Add your speakers

Press **+** on the control page, and CSS looks for speakers.

- **Bluetooth:** put the speaker in pairing mode first, then press **Add**.
- **AirPlay:** press **Pair** and type the code the speaker shows. Speakers that need no code have an **Add** button.
- **USB and HDMI:** these appear on the main page by themselves.

Now pick **CSS** in your iPhone's AirPlay list and play something.

## Get them in time

Bluetooth speakers play late, each by a different amount. With a USB microphone plugged in, put it where you listen, start some music and press **Line up**. Each speaker plays a few short tones, and CSS sets the timing from what it hears.

Without a microphone, press **Timing test**. Every speaker ticks once a second. Pick a speaker and use the − and + buttons until its ticks land together with the others.

Bluetooth delays can change when a speaker reconnects. If the sound drifts apart, line up again.

## When something is wrong

**CSS finds no Bluetooth speakers.** If you added the USB adapter after installing CSS, switch it on with `sudo rfkill unblock bluetooth`. If that doesn't help, unplug the adapter and plug it back in, then check the kernel with `uname -r`. Versions 6.18.45 to 6.18.49 have a bug that makes the TP-Link UB500 and others with the same chip restart over and over. Step 3 above brings a newer version.

**Bluetooth stutters.** Move the adapter away from the Pi with a short USB extension cable, use 5 GHz Wi-Fi, and put fewer speakers on each adapter.

**CSS isn't in the iPhone's AirPlay list.** Check that the phone and the Pi are on the same Wi-Fi, then see what CSS says:

```
journalctl --user -u css -n 50
```

## Update or remove

To update, run `git -C css pull` and then `css/linux/install.sh` again.

To remove CSS:

```
systemctl --user disable --now css
sudo rm /usr/local/bin/css
rm -rf ~/css ~/.config/css ~/.config/systemd/user/css.service ~/.config/wireplumber/wireplumber.conf.d/50-css.conf
```

## How it works

CSS on the Pi is a Python program that uses the same control page and the same AirPlay sender as the Mac app. [Shairport Sync](https://github.com/mikebrady/shairport-sync) receives the music from the iPhone. Every speaker reads the same recording and works out for itself which sample it should be playing, going by the delay that PipeWire reports. Bluetooth speakers are often later than they report, and lining up corrects that.

`tests/run.sh` runs everything on simulated speakers. It needs Docker, and no Pi.
