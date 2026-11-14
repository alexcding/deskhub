# DeskHub

A macOS menu bar app for the things plugged into your desk: route one audio device into
another, set the volume of every speaker and microphone, dim and switch your monitors,
control a BenQ iScreenBar, and wake PCs on your network.

No Dock icon, no dependencies: one native Swift app that starts at login. Click the menu bar
icon for a standard menu with the control panel at the top.

## What it does

| Tab | Controls |
| --- | --- |
| **Home** | The everyday controls in one place, grouped by Audio, Screen, Light and PC: redirect on/off, speaker volume, monitor input and brightness, lamp, and Wake buttons. |
| **Redirect** | Plays any audio input through any output, for example a USB S/PDIF receiver into USB speakers. Gain (0–60 dB), a limiter, sample rate, and live input/output meters. It restarts by itself after unplugging, sleep, or a stalled device. |
| **Sound** | Every output and input device with a volume slider and mute, and one click to make it the Mac's default. |
| **Displays** | Brightness for Apple displays (Studio Display) and for monitors that speak DDC/CI. DDC monitors also get input buttons, so you can flip a screen between the Mac and a console. A BenQ iScreenBar gets power, brightness, colour temperature and auto brightness. |
| **PCs** | Saved PCs with an online/offline dot and a Wake button (Wake-on-LAN). |

## Requirements

- macOS 15 or later, Apple Silicon. Built and tested on macOS 27.
- Xcode Command Line Tools (`xcode-select --install`) to build.

## Build and install

```sh
git clone https://github.com/alexcding/deskhub.git
cd deskhub
./build.sh install
```

`build.sh` compiles a release build, assembles `build/DeskHub.app`, signs it and, with
`install`, copies it to `/Applications` and launches it. It signs with your first
"Apple Development" certificate if you have one, otherwise ad hoc. With an ad-hoc signature
macOS asks for the microphone permission again after each rebuild.

On first launch macOS asks for:

- **Microphone**: macOS guards every audio input behind this permission, including line and
  digital inputs. DeskHub only passes audio from the input you choose to the output you choose.
- **Local network**: used to send Wake-on-LAN packets and to see which saved PCs are online.

## How it works

- **Redirect** wraps the two devices in a private CoreAudio aggregate device (the output is the
  clock, the input is drift-compensated) and copies input to output in one IO callback, with gain
  and a channel-linked limiter. Nothing is recorded or stored.
- **Apple display brightness** uses the private `DisplayServices` framework, which is the only
  interface a Studio Display offers. Re-test after macOS updates.
- **DDC/CI** goes through the private `IOAVService` calls of the Apple Silicon display pipeline.
  Monitors do not report their active input reliably, so the highlighted input button is the
  one last chosen in DeskHub, not a live reading. If a monitor drops its connection to the Mac
  after switching away, switch back with the monitor's own button.
- **iScreenBar** is controlled over USB HID (vendor `0x04A5`, product `0x2501`). Other
  ScreenBar models are not supported.
- **PC status** comes from the ARP table, so a PC shows as online even when its firewall
  blocks ping. The Mac and the PC must be on the same subnet, and Wake-on-LAN must be enabled
  on the PC.

## Limitations

- Private Apple frameworks are used for display brightness and DDC, so the app cannot be
  sandboxed or distributed through the Mac App Store.
- The redirect raises the noise floor along with the signal when you add gain; fix a quiet
  source at the source if you can.
- Avoid running another program that writes iScreenBar settings automatically at the same time.

## Development

```sh
swift build            # debug build
./build.sh             # release .app in build/
```

Launch arguments for the built app: `--log` prints state changes and one level line per second;
`--selftest` exercises gain and sample-rate switching once; `--menutest` opens the menu and steps
through the tabs, logging the menu size for each; `--render DIR` saves PNGs of the panel.

## Credits and licence

MIT, see [LICENSE](LICENSE). The iScreenBar protocol code is adapted from
[iScreenBar-StudioDisplay-Sync](https://github.com/rogerbush007-a11y/iScreenBar-StudioDisplay-Sync)
(MIT); see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

DeskHub is not affiliated with Apple, BenQ or any hardware maker.
