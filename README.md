# SansiOS

An emulated iPhone 11, running as an app on a real iPhone — UTM-style feel,
with JIT.

SansiOS is a SwiftUI front end for [ChefKiss Inferno](https://github.com/ChefKissInc/Inferno),
the QEMU fork that emulates Apple's T8030 (A13) platform well enough to boot
iOS. The emulator is built as a library and loaded into the app: no helper
process, no server, nothing to connect to — the machine runs inside the app
that draws it.

**Base:** this repo is a fork of [MakrSas/Inferno-iOS](https://github.com/MakrSas/Inferno-iOS)
(commit `4bc39702871f5a118d96acbad4df7a675ddf14e0`, 2026-09-25), rebranded
SansiOS (`com.sans.sansios`), with a UTM-style guest picker added
(`app/Sources/SansiOSGuestPicker.swift`: VM list feel, device / iOS version /
jailbreak / RAM / JIT status) and a fixed CI workflow. The upstream README is
kept as `UPSTREAM-README.md`. Inferno is by Visual Ehrmanntraut and the
Inferno team at ChefKiss; this project is unofficial and not affiliated with
or endorsed by ChefKiss. App code GPL-3.0 (see `LICENSE`); the emulator keeps
Inferno's terms (GPL-3.0 as a whole, ChefKiss's own code AGPL-3.0).

**What it is not:** UTM itself cannot boot an iOS guest — stock UTM is not
the engine here and never will be. Inferno is the engine; only the *feel*
(VM list, picker, settings, display) is UTM-style.

## What works (inherited from upstream, iOS 14 guest)

- The guest's screen, drawn from the emulator's own framebuffer memory — no
  VNC, no encoding, no socket. Touches land where your finger is.
- Device buttons, guest internet with no companion VM (USB CDC-NCM + slirp),
  file transfer both ways, one-tap .ipa install into the guest, a package
  manager, a working Cydia (with the app's root-helper repair), a real
  terminal into the guest's shell, battery / status-bar / time-zone mirroring.
- **CPU JIT first.** TCG translation with a JIT buffer. The app refuses to
  start a VM without JIT (see `JIT_PLAN.md`).
- **No GPU.** Software framebuffer only — see `GPU_INVESTIGATION.md` for why
  that is blocked, not skipped.

## What does not

- **Speed.** No KVM on iOS, everything is translated. Boot takes minutes.
  128 MB translation buffer by default; 256 MB measured 21–25 fps on a phone.
- **Only 3 GiB.** iOS kills a process at exactly that, so the guest gets 2 GB.
- **Only three panel sizes** — 828×1792, 752×1336, 640×1136.
- **No App Store apps** (FairPlay), no iOS 16/17/18 guest proven yet.

## Guest matrix

| Device | iOS | Status |
|---|---|---|
| iPhone 11 | 14.0 beta 5 (18A5351d) | **tested** — the only proven guest |
| iPhone 11 | 16.0 | first attempt after 14 — unproven, see `GUEST_MATRIX.md` |
| iPhone 11 | 17.0 | experimental — SPRR bug, unproven |
| iPhone 11 | 18.5 | experimental — boots with many issues per Inferno devs |

Full matrix, IPSW builds, SEP version overrides, and jailbreak bootstraps:
`GUEST_MATRIX.md`. **iOS 16 first** — then 18.5 only as a stretch.

## What you need

- **A jailbroken guest image.** Not distributed here, not optional. Build it
  by ChefKiss's guides, then apply the jailbreak bootstrap (guest only):
  [Inferno setup](https://chefkiss.dev/guides/inferno/),
  [Jailbreak bootstrap](https://chefkiss.dev/guides/inferno-post-setup/jailbreak-bootstrap/).
  See `SETUP.md`.
- **A device that can run the app with JIT.** See `JIT_PLAN.md` — built-in
  JIT (preferred, in-app pairing on iOS 27) or StikDebug as fallback.
- **About 9 GB free** for the guest image (up to ~20 GB while preparing it).

## Installing

1. Build the guest image by ChefKiss's guide, apply the jailbreak patches.
2. Get `SansiOS.ipa` from Releases, or build it yourself (below). Install it
   and your JIT enabler (StikDebug, or nothing extra once built-in JIT lands)
   with any sideloading tool — iLoader, AltStore, Sideloadly.
3. Set JIT up per `JIT_PLAN.md` (Developer Mode, pairing, LocalDevVPN for
   the StikDebug path).
4. Copy the guest images into Files → On My iPhone → SansiOS
   (`AppleSEPROM-Cebu-B1`, `InfernoData/` — see `SETUP.md`). Take
   `root.qcow2`, not the raw `root`.
5. Launch through your JIT enabler, open the menu → **Guest…**, pick the
   version, start the machine.

**Always start it with JIT enabled.** Without JIT the emulator wedges on the
first translated instruction, which looks like a hang. The app checks and
refuses instead.

## Building

You need a Mac with Xcode — built with Xcode 27.0 and the iOS 27 SDK — and the
emulator's dependencies built for arm64 iOS into one prefix (glib, pixman,
libslirp, libucontext, lzfse, libpng, gmp, nettle, libtasn1). Same flow as
upstream (`UPSTREAM-README.md` → Building), with the emulator fork
[MakrSas/Inferno `ios` branch](https://github.com/MakrSas/Inferno/tree/ios):

```bash
git clone -b ios https://github.com/MakrSas/Inferno.git inferno-src
PREFIX=path/to/built/deps ./make-cross-file.sh
meson setup build/inferno inferno-src --cross-file=cross-ios-arm64.txt \
  -Dbuildtype=release -Dprefix=$PWD/prefix \
  -Dshared_lib=true -Db_staticpic=true -Dwerror=false \
  -Dkvm=disabled -Dhvf=disabled -Dwhpx=disabled \
  -Dcocoa=disabled -Dgtk=disabled -Dsdl=disabled -Dcurses=disabled \
  -Dcoreaudio=disabled -Dcurl=disabled -Dlibssh=disabled -Dbzip2=disabled \
  -Dvnc=enabled -Dvnc_jpeg=disabled -Dvnc_sasl=disabled \
  -Dtools=disabled -Dcoroutine_backend=ucontext
ninja -C build/inferno libqemu-aarch64-softmmu.dylib
cd app && ./build.sh
```

### Without a Mac — GitHub Actions

`.github/workflows/build-ipa.yml` does all of the above on GitHub's macOS
runners (`macos-26`, Xcode 27). Run it by hand from the Actions tab
(`workflow_dispatch`); the unsigned `SansiOS.ipa` is attached as artifact
`SansiOS-ipa`. One fix over upstream's workflow: it also clones
`InfernoFSPatcher` — upstream's workflow omits it and `build.sh` exits 1
without it. See `BUILD_STATUS.md` for the current state (no repo yet, no
green run yet — no IPA exists until CI goes green).

## Docs

- `GUEST_MATRIX.md` — guest iOS versions, IPSW builds, SEP overrides, jailbreak bootstraps
- `JIT_PLAN.md` — built-in JIT (preferred) vs StikDebug (fallback), TXM on iOS 26+, on-device steps
- `GPU_INVESTIGATION.md` — why there is no GPU path on an iOS host
- `SETUP.md` — guest image prep, install, first boot, jailbreak inside the guest
- `BUILD_STATUS.md` — CI status and the exact step needed to get a repo + first green run
- `docs/jit/` — the SansVM built-in-JIT reference code/docs this app's v2 adapts
- `RESTORE.md`, `RESTORE-FINDINGS.md` — restoring a guest without a companion VM; where iOS 16 stops

## Legal

Not affiliated with Apple or ChefKiss. iOS firmware is downloaded from
Apple's own servers when you set up a VM; no iOS images are stored here. No
Apple firmware, image or key is distributed here, and none ever will be. For
personal, educational and research use. The jailbreak applies inside the
emulated guest only — the real host phone is never modified.
