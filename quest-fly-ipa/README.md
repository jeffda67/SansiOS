# Quest Fly — iOS (unsigned IPA)

Fly the Quest headlock free-cam from your iPhone. Touch controls and
Bluetooth controller (Xbox / PlayStation / Switch Pro / generic).

## Install (sideload — it's unsigned)

The IPA is unsigned, so it won't install by tapping it. Use one of:

- **AltStore / SideStore** — open the IPA in the app, install with your
  free Apple ID. Free-account installs expire after **7 days**; refresh
  in AltStore/SideStore before then (SideStore can refresh on-device).
- **Sideloadly** — on a computer, drag the IPA in, sign in with your
  Apple ID, install to the iPhone.

Reinstalling mints a new RSA key, so you'll tap Allow in the headset again.

## Connect (read this first)

This build uses **classic ADB WiFi on port 5555** — not the pairing-code
flow. ADB WiFi on 5555 must be enabled on the Quest first:

- With root (Singularity), in a root shell on the headset:
  `setprop service.adb.tcp.port 5555; stop adbd; start adbd`
- Or enable it once from another device that already has ADB access
  (`adb tcpip 5555`).

It resets when the Quest reboots — redo it after a reboot.

Then:
1. iPhone and Quest on the same WiFi.
2. Pair your controller in iOS Settings → Bluetooth (optional).
3. Open Quest Fly, enter the Quest IP, port 5555, tap **Connect**.
4. First time: allow **Local Network** when iOS asks, and tap **Allow**
   in the headset to pair this iPhone's RSA key.
5. Tap **Fly ON** (or press A on the controller).

## Controls

| Input | Does |
|---|---|
| Left stick / touch stick | Move (analog) |
| Right stick / drag right pad | Look any direction (full 360°, over the top) |
| RT / LT (RB / LB too) | Up / down |
| A | Fly ON/OFF |
| B | Reset |
| X hold / Y toggle | Boost |
| D-pad | Strafe + up/down |

## If it won't connect

- **Can't reach / timed out** — same WiFi? Right Quest IP? Port 5555
  enabled (see above, resets on reboot)? Local Network allowed for
  Quest Fly in iOS Settings → Privacy → Local Network?
- **Stuck on "Tap Allow"** — put the headset on and accept the prompt.
- **Controller not showing** — pair it in iOS Bluetooth settings first,
  then reopen the app.

## Build

Source is Swift/SwiftUI, no third-party dependencies. CI:
`.github/workflows/build-questfly-ipa.yml` (macOS runner, XcodeGen,
unsigned archive, IPA artifact). Local Mac build: `xcodegen generate`,
open `QuestFly.xcodeproj`, build with signing disabled, zip
`Payload/QuestFly.app` into an `.ipa`.

