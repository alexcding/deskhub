# DeskHub

A macOS menu bar app for the things plugged into your desk: route one audio device into
another, set the volume of every speaker and microphone, dim and switch your monitors,
control a BenQ iScreenBar, and wake PCs on your network.

No Dock icon, no dependencies: one native Swift app that starts at login. Click the menu bar
icon for a panel under it; click elsewhere or press Esc to close it. The gear at its top right opens Settings
(including Start at Login) and the power button quits. Requires
macOS 26 or later.

## What it does

| Tab | Controls |
| --- | --- |
| **Home** | The everyday controls in one place, grouped by Audio, Screen, Light and PC: speaker volume and mute, monitor brightness, lamp, and Wake buttons. |
| **Sound** | Output and input pop-ups that set the Mac's defaults, with volume and mute, and the current format at a glance; then a volume slider for each app playing sound (simulators share one). Sample rate and bit depth are set in Settings → Sound. |
| **Headphones** | Connected Bluetooth headphones: codec, bitrate, sample rate and battery, and a switch between AAC and L2HC for Huawei headphones. With L2HC, also the bitrate (Auto goes lower while Bluetooth is busy) and their low latency mode, for less delay. Its menu lists the paired headphones: choosing one connects it and plays to it. Auto switch makes them the output when they connect; when they leave, macOS chooses the next one. |
| **Displays** | Brightness for Apple displays (Studio Display) and for monitors that speak DDC/CI, and input buttons for DDC monitors. |
| **Light Bar** | The BenQ iScreenBar: power, brightness and colour; switches for auto light, follow display, auto colour, sleep sync, auto tone, Hue sync, presence and video mode; and the preset. Presence, ambient light, modes and Hue are set in Settings → Light Bar. |
| **PCs** | Saved PCs with an online/offline dot and a Wake button (Wake-on-LAN); they are added and edited in Settings → PCs. |

**Huawei headphones** can play with their own L2HC codec (24-bit 48 kHz, up to 528 kbps) instead of
AAC, over the Mac's built-in Bluetooth. Turn it on in the Headphones tab; it starts by itself when
the headphones are connected to this Mac and are its output, and the volume keys then set their
volume. Tested with the FreeClip 2. While it is on their microphone can't be used, and video may
run slightly ahead of the sound.

The keyboard's brightness keys change the display under the pointer (Apple displays and DDC
monitors), with the system's brightness pop-up on that display. Works with Apple keyboards and
with keyboards that send F14/F15 for brightness (Keychron, Logitech). Needs Accessibility access.

Everything that needs typing or setup lives in the **Settings** window (⌘, from the panel):

- **Redirect**: the on/off switch, which input plays through which output, sample rate, gain,
  limiter ceiling, and its status. The redirect restarts by itself after unplugging, sleep, or a
  stalled device.
- **Displays**: name each monitor input ("Mac", "Switch") and hide the ones you do not use.
- **Light Bar** (BenQ iScreenBar): power, brightness, colour temperature, auto light, video mode;
  sleep sync and brightness follow with a Studio Display; automatic colour temperature by time of
  day or True Tone; ambient-light rules with calibration points; presence detection; presets and
  per-app modes; and Philips Hue lights that follow the lamp.
- **PCs**: add, edit and remove PCs, and scan the network to pick one from a list.

## Requirements

- macOS 26 or later, Apple Silicon. Built and tested on macOS 27.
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
- **System audio recording** (asked the first time you turn an app down or use L2HC): both
  work by capturing sound and playing it back elsewhere. Nothing is recorded or stored.
- **Bluetooth** (asked when you turn on L2HC): to send sound to the headphones.

## How it works

- **Redirect** wraps the two devices in a private CoreAudio aggregate device (the output is the
  clock, the input is drift-compensated) and copies input to output in one IO callback, with gain
  and a channel-linked limiter. Nothing is recorded or stored.
- **Per-app volume** gives each app below 100% a CoreAudio process tap (macOS 14.2 and
  later) that mutes it at the source, together with its helper processes (browser tabs,
  Safari's WebKit process). All simulators count as one app. One private aggregate device
  takes the taps as inputs and plays them to the Mac's output at each app's volume. Apps at
  100% are not touched. Audio runs only while a turned-down app is playing, and stops 10
  seconds after, so the Mac can still sleep. If DeskHub quits, macOS removes the taps and
  every app plays as normal.
- **L2HC** sends the Mac's sound to the headphones itself. A tap takes everything the Mac plays
  (each app still at its own volume), and DeskHub encodes it and sends it over Bluetooth channels
  it opens through bluetoothd's private interface, after making macOS let go of the headphones'
  audio. The method and the channel code come from Blue Bloom. Re-test after macOS updates. If
  anything fails, the headphones go back to macOS and AAC. Codecs are described in
  `Services/L2HC/HeadphoneCodec.swift` (headphones they are for, bitrates, sample rate, encoder);
  the stream and the Headphones tab follow that, so another codec is one more type there.
- **AAC's bitrate** and the codec macOS chose come from bluetoothd's log, as macOS has no interface
  for them. It is read once each time headphones connect, and takes an administrator's account;
  without it they are just not shown. For AAC it is the highest bitrate, which varies with the sound.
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
- A turned-down app plays to the Mac's current output, even if it chose another device itself.
  When it starts playing after a quiet spell, the first fraction of a second can be lost.
- Avoid running another program that automates the iScreenBar at the same time. DeskHub pauses its
  own lamp automation while iScreen Menu is running.

## Development

```sh
swift build            # debug build
swift test             # unit tests
./build.sh             # release .app in build/
```

Source layout under `Sources/DeskHub`:

- `App/`: the AppKit shell (status item, panel window, brightness keys, Settings window).
- `Services/`: system access behind protocols (audio devices, the redirect engine, displays and
  DDC, the light bar, Hue, the PC network), each with a live implementation.
- `ViewModels/`: one `@Observable` view model per feature. They take the service protocols, do no
  work in `init`, and are refreshed by `AppViewModel`, which owns the only timers.
- `Views/`: SwiftUI views for the panel and the Settings window.

Tests in `Tests/DeskHubTests` drive the view models through fakes of the service protocols.

Launch arguments for the built app: `--log` prints state changes and one level line per second;
`--selftest` exercises gain and sample-rate switching once; `--menutest` opens the panel and steps
through the tabs, logging the panel size for each; `--scantest` runs one network scan and logs the
counts; `--render DIR` saves PNGs of the panel.

## Credits and licence

MIT, see [LICENSE](LICENSE). The light bar and Hue code is adapted from
[iScreenBar-StudioDisplay-Sync](https://github.com/rogerbush007-a11y/iScreenBar-StudioDisplay-Sync)
(MIT); see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

DeskHub is not affiliated with Apple, BenQ or any hardware maker.
