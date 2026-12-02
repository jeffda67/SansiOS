# JIT plan — SansiOS on iPhone 15 / iOS 27

## The rule

**The app never starts a VM without JIT.** TCG needs a JIT buffer; without
executable memory the translator wedges on the first translated instruction
and looks like a hang. The existing `app/Sources/JIT.swift` already enforces
this (checks, refuses, explains) — the picker in
`SansiOSGuestPicker.swift` surfaces the same status before you tap start.

## The two paths

| | Built-in JIT (preferred) | StikDebug (fallback) |
|---|---|---|
| How | StikJIT embedded in the app; in-app pairing on iOS 27; TXM JIT on iOS 26+ | External StikDebug app attaches a debugger; assign its script, launch SansiOS through it |
| User installs | SansiOS only | SansiOS + StikDebug + LocalDevVPN (App Store) |
| Pairing | In-app on iOS 27; import a `.mobiledevicepairing` file on iOS 26 | Pairing file imported into StikDebug |
| Status | **Preferred but UNVERIFIED** — not in this build yet (see below) | **Works today** per upstream MakrSas README |

## Preferred: built-in JIT

This is the choice sans already made for SansVM ("build built-in JIT
first"). The reference implementation lives in `docs/jit/` — copied from
`~/workspace/vm-builtin-jit/jit/`, written for UTM but adaptable:

- `JIT26Protocol.md` — the TXM/SPTM protocol (iOS 26+, A15+/M2+ hardware;
  iPhone 15 is A16, so TXM applies): the old debugger-flag-only path can no
  longer produce executable memory. Each executable region must be prepared
  through the debug connection first: `brk #0xf00d`, command in x16, args in
  x0/x1 — `JIT26PrepareRegion(address, length)` (x16 = 1, returns RX address
  in x0), `JIT26Detach()` (x16 = 0). Order: start JIT acquisition, wait for
  `CS_DEBUGGED` before any `brk` (a `brk` with no script attached crashes),
  prepare every initial RX region, create writable aliases, detach, mark
  ready only after prepare + detach succeed. Regions must be preallocated
  before detach — a later region cannot be prepared by a detached script.
- `JITHelper.md` — the helper-extension architecture: two processes, because
  a process that attaches a debugger to itself deadlocks. Host app (target
  PID, pairing settings, get-task-allow check) → XPC → helper app extension
  (StikJIT 1.9.0 xcframework, DDI cache, blocking work). Classic app
  extension on `com.apple.ar.viewer`; ExtensionKit does not survive a
  sideloader renaming the bundle id. Helper deployment target iOS 17.4+.
  DDI cache in helper `Library/StikJIT/`; pre-iOS 26.4 three-file
  personalised DDI, iOS 26.4+ five-file cryptex DDI. Info.plist needs
  `NSLocalNetworkUsageDescription`, `NSBonjourServices: _remotepairing._tcp`,
  `UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`.
- `JITPairing.swift` — pairing file import (store in Keychain, never log
  contents), in-app pairing on iOS 27+ (`Settings > Privacy & Security >
  Developer Mode > Pair with <App>`, enter the code); iOS 26 has no in-app
  pairing, use a computer-made file.
- `JITEntitlements.swift` — `get-task-allow` check via Security SPI
  (`SecTaskCreateFromSelf` / `SecTaskCopyValueForEntitlement`); must run in
  the host process against the target PID.
- `JITSetup.md` — the on-device steps (copied verbatim below, adapted).

### Why it is NOT in this build yet — the honest gap

1. **Build system.** The SansVM reference code was written for UTM's Xcode
   project. This app builds with raw `swiftc` (`app/build.sh`) — no Xcode
   project, no app-extension target, no xcframework embedding. A classic app
   extension + embedded `StikJIT.xcframework` + XPC cannot be produced by
   the current build script. Landing built-in JIT means either migrating
   this app to an Xcode project (xcodegen, like iPhone-VM's Mac project) or
   teaching `build.sh` to build and package an `.appex` by hand. That is a
   v2 build change, not a code paste.
2. **The reference code is unfinished.** `JITEntitlements.hasGetTaskAllow`
   returns `false` (placeholder — fails closed), `JITPairing.keychainData()`
   returns `nil` (TODO), and none of it was ever merged into UTM, let alone
   run on a device. It is a plan + scaffolding, not a proven component.
3. **TXM Part 1 is open for Inferno's allocator.** Per `JIT26Protocol.md`:
   if the app already enables JIT successfully after manual selection in
   StikDebug, skip Part 1. UTM uses `legacy.js`. New apps should use
   `universal.js`. Whether Inferno's TCG allocator on iPhone 15 / iOS 27
   works with `legacy.js`, needs `universal.js`, or needs the `brk #0xf00d`
   prepare-region protocol implemented in the allocator is **unverified** —
   the first on-device JIT test decides it. The picker defaults the mode to
   built-in but the app today can only prove the StikDebug path.

**Do not claim built-in JIT works until a build + on-device test proves
it.** Until then it is preferred-but-unverified, and StikDebug is the path
that ships.

## Fallback: StikDebug (works today, per upstream)

1. Install SansiOS + StikDebug with any sideloading tool (iLoader,
   AltStore, Sideloadly). Install **LocalDevVPN** from the App Store.
2. Turn on Developer Mode: Settings → Privacy & Security → Developer Mode
   → On, restart when asked.
3. Turn LocalDevVPN on. JIT reaches lockdownd through its loopback
   10.7.0.1. Works on Wi-Fi or with no network; not while cellular data is
   in use (turn cellular off if it fails).
4. Put your pairing file into StikDebug (iLoader can hand it over, or
   AirDrop the `.mobiledevicepairing` file to the phone → Save to Files →
   StikDebug → Import Pairing File). A pairing file is device-specific —
   never use one from another phone, never share it. It expires after an
   iOS update / reset; make a new one then.
5. In StikDebug, long-press SansiOS → **Assign Script** → pick
   `legacy.js` (UTM's working script; try `universal.js` first if legacy
   fails on iOS 27 / TXM — see the open question above).
6. Launch SansiOS **through StikDebug** every time. Check the app's folder
   appeared in Files → On My iPhone → SansiOS.
7. **Always start it through StikDebug.** Without JIT the emulator wedges
   instead of failing cleanly. The app checks and refuses instead.

JIT does not stay on: every time you close the app, enable JIT again before
starting a VM.

## On-device steps — built-in path (once v2 lands)

1. Developer Mode on (as above), restart.
2. Install LocalDevVPN from the App Store, connect it.
3. Pair in the app: Settings → JIT → JIT setup → In-app → Start pairing,
   allow Local Network, then Settings → Privacy & Security → Developer Mode
   → Pair with SansiOS, enter the code shown.
   - Fallback, iOS 26 style: make a pairing file once on a computer with
     iDevicePair / iLoader / JitterbugPair, copy the `.mobiledevicepairing`
     file to the phone, then in the app Settings → JIT → JIT setup → Import
     pairing file.
4. In the app: Settings → JIT → Check setup. It checks VPN reachability,
   downloads / mounts / verifies the matching Developer Disk Image, and
   shows Ready or the exact error.
5. Tap Enable JIT. Every launch, enable JIT again before starting a VM.

## If it fails

- `get-task-allow missing` — reinstall with a signing method that preserves
  it. App Store installs never have it.
- `Import a valid pairing file` — file missing, for another device, or
  expired after an iOS update / reset. Make a new one.
- `LocalDevVPN not routing` — connect LocalDevVPN, turn cellular data off,
  try again.
- `DDI stale after iOS update` — Settings → JIT → Reset Developer Disk
  Image, then Check setup again.
- `Failed to add observer` / helper not found — the sideloader renamed the
  bundle id and the helper lookup failed. Reinstall, do not rename manually.

## Entitlements the app needs

- `get-task-allow` — required for any debugger-based JIT (both paths).
  Sideloaders must preserve it; a re-sign that drops it breaks JIT with the
  error above.
- `dynamic-codesigning` is **not** required — the debugger path is what
  provides executable memory. The app already carries
  `app/Resources/entitlements.plist`; the helper extension (v2) gets its own
  entitlements from the StikJIT integration.
- `com.apple.developer.kernel.increased-memory-limit` does **not** lift the
  3 GiB process ceiling — nothing does. Guest stays at 2 GB.

## Host requirements (iPhone 15, iOS 27)

- iPhone 15 base, 6 GB RAM, iOS 27, Developer Mode on.
- TXM/SPTM present (A16) — the TXM protocol above applies.
- Free space ~9 GB for the guest image (more while preparing it).
- Host is never jailbroken and never modified. All jailbreaking happens
  inside the emulated guest.
