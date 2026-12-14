# SansMem

A minimal, stability-first memory editor for **jailed (non-jailbroken) iOS**,
built for iPhone 15 / **iOS 27+**. Think "tiny iGameGod, but boring on purpose":
it does less, so it should crash less.

SansMem is **not** a jailbreak and not a standalone app. It is a `.deb` /
`.dylib` that Sideloadly injects into **one game's decrypted IPA** at a time.

## What v1 does

- Floating **SM** button (draggable) + panel, shown ~3 seconds after launch
- Exact-value memory search of the game's own process:
  **Int32 / Int64 / Float / Double**
- Refine: **= Exact, ↑ Inc, ↓ Dec, ≠ Changed, = Same**
- Results list with address + current value, Refresh, tap a result to
  **write a new value** or **freeze** it (rewritten every 0.1 s)
- **Speed hack (opt-in, default 1.00x = off):** slider 0.1x–5x, presets
  0.5/1/2/3/5x, 1x reset button, smooth ~0.6 s ramp, no time jump when
  toggling or changing speed

## What v1 deliberately does NOT do

No inline hooks, no MobileSubstrate/ElleKit dependency, no speed hack at
launch, no offset patcher, no auto-touch, no tweak injection framework.
The constructor does almost nothing except schedule the UI after a delay.
That is the whole stability strategy: iGameGod instant-crashing on open is
usually load-time hook/injection work; SansMem has almost none.

### Speed hack details and warning

- Implemented with **DYLD interpose rebinding only** (`__DATA,__interpose`):
  dyld rewires pointers to `mach_absolute_time`, `mach_continuous_time` and
  `clock_gettime` (monotonic clocks) at load. No code is patched at runtime.
- **Wall clock is not scaled** (`CLOCK_REALTIME`, `gettimeofday`, `NSDate`).
  Scaling it breaks dates/TLS/networking. Games that read wall clock for
  timers will not speed up; most game loops use the monotonic clocks above.
- If interposing does not take effect on a given iOS/game combination, the
  slider simply does nothing — it should not crash. This is **unverified on
  device** until you test it (see below).
- **Speed hack is the most crash/desync-prone feature.** Physics, animation,
  networking and anti-cheat all assume real time. Online games may desync,
  rubber-band, kick or ban you. **Test it last**, only after memory search
  works, start at 1.5–2x in an offline/safe spot, and go back to 1x if
  anything looks wrong. Returning to 1x keeps the accumulated time offset so
  the clock does not jump backwards; fully resetting the offset needs an
  app restart.
- Side effect: system timers inside the game (including SansMem's own freeze
  timer) also run at the scaled rate.

## Limits (read this)

- **Per-game injection.** Every game needs its own decrypted IPA + injection.
  The App Store copy of the game is untouched and has no SansMem in it.
- **Free Apple ID signing expires every 7 days.** Re-sideload to refresh.
  Your save data in the sideloaded copy is separate from the App Store copy.
- **Server-side values don't stick.** Coins/gems/health stored on a server
  will snap back or get rejected no matter what the memory editor says.
  Offline/local values are the realistic target.
- **Anti-cheat may still crash or ban.** A game that detects injection can
  close on launch even with a minimal dylib. SansMem reduces load-time
  crash causes; it cannot make a protected game accept injection.
- Search is exact-value only in v1 (no fuzzy/unknown initial scan), results
  are capped at 10,000, and only readable+writable memory regions are scanned.

## Install with Sideloadly (Windows PC)

You need: the built `SansMem.deb` (or `SansMem.dylib`), a **decrypted IPA**
of the game, Sideloadly on your PC, your iPhone + cable, Developer Mode on
(Settings → Privacy & Security → Developer Mode), and your Apple ID for signing.

### A/B test first (important)

1. **Test A:** Sideload the decrypted game IPA **alone**, no injection.
   Open it. If it instant-crashes alone, the IPA/signing is the problem —
   SansMem cannot fix that. Get a fresh decrypted IPA of the current version.
2. **Test B:** Sideload again, this time injecting SansMem (below).
   If A works and B instant-crashes, tell Flint the game name + that result;
   that points at injection detection or a SansMem load bug.
3. **Test C (only if B crashes):** redo B with **Sideload Spoofer ON** and
   **Remove App Extensions** checked in Sideloadly Advanced Options.

### Injecting

1. Open Sideloadly, connect the iPhone, drag the decrypted game IPA in.
2. Open **Advanced Options**, enable **Inject dylibs/frameworks** (tweak injection).
3. Drag in `SansMem.deb` (or `SansMem.dylib` — either works; the deb just
   wraps the same dylib).
4. Start. Enter your Apple ID/password when asked. Let it sign and install.
5. On the iPhone: Settings → General → VPN & Device Management → trust your
   Apple ID profile.
6. Open the game, wait ~3 seconds, tap the blue **SM** button.
7. **First test memory search only. Leave speed at 1.00x.** Search a value
   you can see (e.g. coins = 100), change it in game, refine with
   ↑ Inc / ↓ Dec / = Exact with the new value, narrow to a few results,
   then tap one and Write. Freeze only after a write is proven to work.
8. Only after that works, try speed: 2x preset, watch the game timer/physics,
   then back to 1x.

## Building

This was written on a Linux box with no Xcode, so **it is not proven to
compile until the GitHub Actions run goes green**, and not proven on device
until you test it. First CI run is the real compile check.

### Option 1: GitHub Actions (no Mac needed)

1. Create a new **empty** GitHub repository (suggested name: `SansMem-iOS`).
   Do not add a README/.gitignore in the create screen.
2. Upload the **contents** of this folder (not the zip itself) to the repo:
   `src/`, `tools/`, `build.sh`, `README.md`, and the workflow at exactly
   `.github/workflows/build.yml`.
   - GitHub's web upload can drop hidden folders. If `.github` does not
     appear after uploading, create that one file manually in the repo:
     **Add file → Create new file**, type `.github/workflows/build.yml` as
     the name, paste the workflow contents, commit.
3. The push triggers the **Build SansMem** workflow (macos-26 runner, latest
   Xcode). Wait for it to go green.
4. Open the finished run → **Artifacts** → download `SansMem-<sha>`.
   Inside: `SansMem.deb` and `SansMem.dylib`.
5. If the run fails, send Flint the red step's log text — do not keep
   re-running blindly. A runner-capacity failure ("job was not acquired")
   is the one case where a plain re-run is right.

### Option 2: Local Mac

```sh
chmod +x build.sh
./build.sh
# -> dist/SansMem.dylib (arm64 + arm64e, iOS 27.0+) and dist/SansMem.deb
```

Requires Xcode with the iPhoneOS 27 SDK. `build.sh` fails loudly if the SDK
is older than 27 instead of silently building for the wrong version.

## Layout

```
src/SansMem.m                  all of SansMem (UI + scanner + speed hack)
tools/make_deb.py              .deb packaging (python3 only, no dpkg/brew)
build.sh                       macOS build: clang arm64+arm64e, lipo, deb, verify
.github/workflows/build.yml    CI build + artifact upload
```

The `.deb` contains `Library/MobileSubstrate/DynamicLibraries/SansMem.dylib`
plus a filter plist, which is the layout Sideloadly extracts from when
injecting. It declares **no** MobileSubstrate dependency, because on a jailed
phone there is no substrate — Sideloadly does the injection.
