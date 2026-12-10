# Colorcast

A macOS menu bar app that casts your screen's colour onto the lights around your desk. It finds the dominant colour on screen and sends it to a Bluetooth LED strip, and optionally to your keyboard's backlight. It works with no hub, no extra hardware and no vendor app.

## Use cases

- **Bias lighting behind a monitor or desk:** a strip taped behind the desk edge glows with whatever is on screen. This softens the contrast between a bright screen and a dark room.
- **Films and series:** the room takes on each scene's colour, such as a red sunset or a blue night shot, and eases between them as the scene changes.
- **Games:** the lights follow the game's palette without flickering through explosions and muzzle flashes.
- **Music videos and visualisers:** the strip moves with the video's colours while staying calm.
- **Everyday work:** with documents and code on screen, the strip settles to a warm white that is bright in light mode and dim in dark mode, rather than a distracting colour.
- **Matching the keyboard to the screen:** on a supported keyboard, the backlight takes the same colour and gives your own lighting back when you stop.

## What you need

- A Mac running **macOS 15** or later.
- **Xcode 26** or later, to build it. It supplies the Swift 6.2 compiler and `actool`, which compiles the app icon.
- An **Apple Development certificate** (free with an Apple ID in Xcode → Settings → Accounts). This is optional but recommended; see [Install and run](#install-and-run).
- A Bluetooth LED strip controller that speaks one of these protocols:

  | Protocol | Typical names | Status |
  | --- | --- | --- |
  | MELK | `MELK-OA10…` | Tested on real hardware |
  | ELK-BLEDOM | `ELK-BLEDOM…`, `BLEDOM…` | Built from the known protocol, untested |
  | Triones | `Triones…`, `QHM-…` | Built from the known protocol, untested |
  | LEDDMX | `LEDDMX-…` | Built from the known protocol, untested |

- Optionally, a **Kreo Swarm 65** keyboard connected over Bluetooth. Other keyboards built by Rongyuan (USB vendor ID `0x3151`) that use the same lighting channel may work too, but are untested.

## Install and run

```bash
git clone <this repo> Colorcast
cd Colorcast
./build.sh
open build/Colorcast.app
```

`build.sh` builds a release binary, wraps it in `build/Colorcast.app`, compiles the app icon and signs it with the first Apple Development certificate in your keychain. To pick a certificate yourself, set `SIGN_IDENTITY="Apple Development: …"`. Without a certificate it falls back to ad-hoc signing. The app still works, but macOS forgets its permissions after every rebuild.

On first launch macOS asks for three permissions:

1. **Bluetooth**, to talk to the strip. Allow it in the prompt.
2. **Screen Recording**, to see the screen's colours. Turn Colorcast on in System Settings → Privacy & Security → Screen & System Audio Recording, then click **Reopen App** in the menu. macOS only applies this permission after a relaunch.
3. **Input Monitoring**, only needed for keyboard sync. macOS guards every keyboard behind it. Colorcast only sends lighting commands and never reads your key presses.

## Using it

Click the LED bulb icon in the menu bar.

- **Switch (top right):** turns screen sync on or off. Off powers the strip down and gives the keyboard its own lighting back.
- **Swatch:** shows the colour the strip is showing right now.
- **Brightness:** from 5% to 100%.
- **Keyboard:** syncs the keyboard too. Its status line shows whether one is connected.
- **Display:** appears with more than one display, and picks which screen to follow.
- **Nearby:** shown while no strip is connected. Click a device to connect to it.
- **Forget Strip:** disconnects and stops reconnecting, so you can pick a different strip.

Colorcast connects to a likely strip nearby on its own and remembers it. After that it reconnects whenever the strip is back in range or powered on again.

## How it works

1. **Capture:** ScreenCaptureKit streams a tiny 96 × 54 copy of the chosen display, up to 30 times a second. The cursor is left out.
2. **Pick the colour:** each pixel's hue is sorted into one of 24 buckets, with vivid pixels counting for more. Black and grey pixels are ignored. The biggest hue wins and is blended with a warm white according to how much of the screen it covers. The current colour keeps winning until another one is clearly bigger, so two similar-sized colours don't flip back and forth.
3. **Smooth it:** a clearly new colour, such as a scene change, starts an eased blend over about 0.45 s. It eases out of the old colour and into the new one, and stays bright through the middle. Smaller changes glide calmly. Rapid flashing blends into one steady colour.
4. **Send it:** colours go to the strip about 11 times a second, just under what the strip's Bluetooth link can carry. Every 2 seconds a confirmed write checks whether colours are queuing up, and the pace slows down or speeds up to match. The keyboard gets up to 30 colours a second through its own Screen Sync mode.

## Limitations

- **One colour for the whole strip.** These controllers take a single colour, so there's no left-to-right ambient effect. Per-LED zones would need an addressable controller (for example an ESP32 running WLED), which Colorcast doesn't support yet.
- **About 11 colours a second.** The strip's Bluetooth link caps how fast it can change. A scene change takes about 0.4 s to land, and the strip deliberately doesn't follow fast flicker.
- **Approximate colours.** An LED strip can't match a screen exactly. Whites are warmed, because RGB LEDs render full white as a cold blue, and dark colours glow softer than bright ones.
- **One strip, one keyboard and one display at a time.**
- **The strip allows one connection.** If its phone app is connected, your Mac can't connect. Close the phone app first.
- **Protected video may read as black.** macOS can block screen capture of DRM-protected video, for example in the Apple TV app or some streaming sites in Safari. The strip then dims as if the screen were black.
- **Keyboard support is narrow.** Only the Kreo Swarm 65 over Bluetooth is tested. The whole keyboard takes one colour, not per-key lighting.
- **Brightness is applied in the app.** Where the protocol allows it, the strip's own brightness is set to full when it connects, and the slider scales the colours instead.
- **Built locally only.** The app isn't notarised or distributed, and doesn't open at login yet.

## Edge cases

| Situation | What Colorcast does |
| --- | --- |
| Black or very dark screen | The strip fades towards off. The keyboard stays at 30% at least, and shows a soft warm white on a black screen so the keys stay readable. |
| Mostly white or grey screen (documents, code) | A warm white at the screen's overall brightness: bright for light mode, dim for dark mode. |
| A small patch of colour | Colour covering less than 2% of the screen is ignored. Between 2% and 10% it blends in gradually instead of popping on. |
| Two colours of similar size | The current one is kept until the other is clearly bigger, so the strip doesn't flip back and forth. |
| A single short flash | The eased blend starts slowly, so a flash of about 100 ms only nudges the strip slightly. |
| Rapid flashing or strobing | Three new colours within a second switch to a calm glide. The strip settles on a steady mix until the screen holds a colour again. |
| Screen not changing, or display asleep | No new frames arrive, so the strip stays on its last colour. Use the switch to turn it off. |
| The followed display is unplugged | Capture stops and the strip stays on its last colour. Pick another display, or turn sync off and on, to restart. If the saved display is missing at start, Colorcast follows the first display it finds. |
| Strip loses power or goes out of range | Colorcast keeps trying to reconnect, and picks up again when the strip is back. |
| A neighbour's strip is nearby | Colorcast only connects on its own to a strip with a strong signal (above −75 dBm). Others show in Nearby for you to pick. |
| Colours backing up on a slow link | The 2-second queue check sees the delay and slows the pace (down to one colour every 300 ms) until it clears. |
| Quitting Colorcast or turning sync off | The keyboard gets its own lighting back. |
| Colorcast crashes or is force-quit while syncing the keyboard | The keyboard stays in Screen Sync mode on its last colour. Open Colorcast, then turn Keyboard on and off to restore your lighting, or change the lighting on the keyboard itself. |
| Screen Recording just allowed | macOS only applies it after a relaunch. Click **Reopen App**. |
| An unsupported strip | The menu says it isn't supported yet, and the log lists its Bluetooth characteristics so a protocol can be added. |

## Troubleshooting

Colorcast logs to the unified log under the subsystem `dev.colorcast.Colorcast`, with the categories `strip`, `capture` and `keyboard`. In zsh, use the full path `/usr/bin/log`, because `log` on its own is a shell builtin:

```bash
/usr/bin/log stream --predicate 'subsystem == "dev.colorcast.Colorcast"'
```

Useful lines:

- `Ready: <name> speaks <protocol>`: the strip is connected and taking colours.
- `Colours reach the strip in N ms`: the link's delay. About 100–250 ms is healthy.
- `Colours waited N ms to reach the strip; now one every N ms`: the link was backing up and the pace slowed.
- `Per second: … screen frames, … strip, … keyboard`: rates for the first 30 seconds after sync starts.

To record 30 seconds of what the screen showed and what each light was sent, launch with `--trace`. It writes `trace.csv` to the project folder:

```bash
open build/Colorcast.app --args --trace
```

### Adding a strip

If your controller isn't recognised, connect to it from Nearby and read the `strip` log. It lists every characteristic the controller offers. Add the protocol to `StripProtocol.swift`: how to recognise it, plus its handshake, setup, power and colour commands.

## Project layout

| File | What it does |
| --- | --- |
| `ColorcastApp.swift` | The menu bar app |
| `MenuView.swift` | The menu's controls |
| `GlowModel.swift` | Connects the screen to the lights; settings |
| `ScreenSampler.swift` | Screen capture |
| `FrameColor.swift` | Picks the dominant colour from a frame |
| `ColorFilter.swift` | Smoothing: the strip's eased blend, and the keyboard's adaptive filter |
| `LEDStrip.swift` | Finds, connects to and paces the Bluetooth strip |
| `StripProtocol.swift` | Each strip controller's commands |
| `KeyboardLight.swift` | The keyboard's lighting channel |
| `RGB.swift` | Colour types, Oklab and loggers |
| `Resources/AppIcon.icon` | The app icon, an Icon Composer file. Its three layers are the lit wall and desk, the monitor (with Liquid Glass) and the sunset on screen. Open it in Icon Composer to edit it. |
