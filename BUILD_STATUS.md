# Build status — SansiOS

## Current status: scaffold complete, NO IPA EXISTS YET

- Scaffold: `~/workspace/inferno-ios-iphone/` — full base copy of
  MakrSas/Inferno-iOS @ `4bc39702871f5a118d96acbad4df7a675ddf14e0`
  (2026-09-25), rebranded to SansiOS (`com.sans.sansios`), plus:
  - `app/Sources/SansiOSGuestPicker.swift` — UTM-style guest picker (device,
    iOS version, jailbreak toggle, RAM, JIT status), wired into the control
    menu (menu → **Guest…**).
  - `.github/workflows/build-ipa.yml` — upstream workflow adapted (artifact
    `SansiOS-ipa`, `app/SansiOS.ipa`) **plus the missing InfernoFSPatcher
    clone step** (upstream's workflow omits it and `build.sh` exits 1
    without it).
  - `GUEST_MATRIX.md`, `JIT_PLAN.md`, `GPU_INVESTIGATION.md`, `SETUP.md`,
    this file. `docs/jit/` holds the SansVM built-in-JIT reference code.
- CI: **not run — no repository exists yet.** No green run, no artifact, no
  IPA. Nothing here has been compiled (this Linux VM cannot run Xcode).
  The Swift changes are small and mechanical, but uncompiled until CI runs.

## Why no repo / no push yet

The GitHub App connection is scoped to `tabletsyourmpm-cpu` (selected
repositories) and **cannot create a repository** — and this is a new app
that must NOT go into `monhtly/SansVM`. Per the build skill, a 403 on repo
creation / pushing a workflow file means stop retrying the connector and
have the user create the repo or upload through the browser. No push was
attempted.

## Exact step sans must do

1. On github.com, signed in as **monhtly**, create a new **public** empty
   repository named **`SansiOS`** (suggested; `InfernoPhone` is the
   alternate — either is fine, the workflow does not depend on the name).
   Do not add a README / .gitignore / license in the web flow (it must
   start empty so the upload does not conflict).
2. Upload the tree from `~/workspace/inferno-ios-iphone/` — either via the
   browser (Add file → Upload files; if the tree is too big for the web
   uploader, zip it first and use git from a computer), or from a computer:
   `git init && git add . && git commit -m "SansiOS: Inferno-based iOS emulator, UTM-style picker, CPU JIT first" && git remote add origin https://github.com/monhtly/SansiOS.git && git push -u origin main`.
3. Then: Actions tab → **Build SansiOS.ipa** → Run workflow (it is
   `workflow_dispatch` only — it costs ~30 min of macOS runner time).
4. When the run goes green, the `SansiOS-ipa` artifact holds the unsigned
   IPA. Install with a sideloading tool + JIT per `JIT_PLAN.md`.

## What to expect from the first run

- **Most likely failure: macOS runner capacity.** SansVM runs #6/#7 failed
  exactly this way (GitHub could not acquire a macOS arm64 runner). A
  queued-forever / never-acquired job needs a re-run, not a code fix.
- **Next most likely: the iOS 27 SDK.** The app builds with Xcode 27.0 on
  `macos-26`. If the runner image changes or the Xcode select step fails,
  that is a workflow fix, not an app fix.
- **The InfernoFSPatcher clone** is now in the workflow; the remaining
  known upstream gap it does not cover: the meson build clones
  `MakrSas/Inferno` at branch `ios` floating (not pinned to a commit).
  Record the commit SHA from the first green run's log before changing
  anything else, then pin `emulator_ref` to it.
- **Known non-blocker:** `build.sh` skips the guest tools (fast file
  channel, agent, status bar) if `ldid` is missing — the workflow installs
  `ldid` via Homebrew, so they should build.

## After the first green run

1. Record the upstream Inferno commit SHA from the run log; pin it.
2. Install the IPA on the iPhone 15 (sideload + StikDebug JIT path first),
   copy the iOS 14.0b5 guest image, and prove: JIT status reads ready,
   guest boots to home screen, Cydia + shell + network work.
3. Only then attempt the iOS 16.0 guest (see `GUEST_MATRIX.md` — the
   16.6.1 restore hang is the known blocker to watch for).
4. Built-in JIT (v2): migrate the app to an Xcode project so the StikJIT
   helper extension can be embedded — see `JIT_PLAN.md`. Do not attempt
   before the StikDebug path is proven on-device.
