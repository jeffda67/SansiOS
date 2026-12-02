# Setup — SansiOS

## 0. What you need

- iPhone 15 base, iOS 27, Developer Mode on, ~9 GB free (up to ~20 GB while
  preparing the guest image).
- A computer (Mac or PC) to build the guest image — the phone cannot restore
  an IPSW by itself. The restore path without a companion VM
  (`netlab/muxd.py`, `RESTORE.md`) still runs on a computer; the phone only
  receives the finished image.
- SansiOS installed + JIT working (see `JIT_PLAN.md`).

## 1. Build the guest image (on a computer)

Follow ChefKiss's guides — nothing here replaces them:

- [Inferno setup](https://chefkiss.dev/guides/inferno/)
- [Jailbreak bootstrap](https://chefkiss.dev/guides/inferno-post-setup/jailbreak-bootstrap/)
- `RESTORE.md` in this repo: restoring without the companion VM
  (`netlab/muxd.py` is the USB host, so `idevicerestore` talks to the
  emulator directly). `RESTORE-FINDINGS.md`: what is proven, and exactly
  where iOS 16 stops.

Attempt order (see `GUEST_MATRIX.md`): **iOS 14.0 beta 5 first** to prove
the pipeline, then **iOS 16.0**, then 18.5 as a stretch. Do not start with
18.0 (does not restore) or 16.6.1 (restore ramdisk hangs — dyld getfsstat
loop, documented in `RESTORE-FINDINGS.md`).

The IPSW downloads from Apple during setup. No firmware is bundled in this
repo, ever.

## 2. Copy the image to the phone

Put these in Files → On My iPhone → SansiOS (the empty folders are already
there after first launch):

```
AppleSEPROM-Cebu-B1
InfernoData/root.qcow2        (take the qcow2, NOT the raw 34 GB root)
InfernoData/firmware
InfernoData/syscfg
InfernoData/ctrl_bits
InfernoData/nvram
InfernoData/effaceable
InfernoData/panic_log
InfernoData/sep_nvram
InfernoData/sep_ssc
InfernoData/root_ticket.der
InfernoData/sep-firmware.n104.RELEASE.new.img4
InfernoData/Restore/kernelcache.release.iphone12b
InfernoData/Restore/Firmware/038-44135-124.dmg.trustcache
InfernoData/Restore/Firmware/all_flash/DeviceTree.n104ap.im4p
```

## 3. First boot

1. Enable JIT (StikDebug launch, or built-in Enable JIT once v2 lands).
2. Open SansiOS, menu (the disc button) → **Guest…** → pick iOS 14.0b5,
   jailbreak on, 2 GB RAM.
3. Back in the menu → Start. Boot takes **minutes**, not seconds — that is
   normal (TCG, no KVM). Watch the terminal pane for the kernel log.
4. If the guest never takes an address: menu → *Bring the network up in the
   guest* (runs `ipconfig set en0 DHCP` on the guest console).
5. Known harmless panics seen on the Mac stand: `SEP Panic: :sars/sars`
   and `t8020dart invalid lock state` — just restart the VM.

## 4. Jailbreak inside the guest (guest only)

The bootstrap is required, not a nicety — without bash on the guest console
there is no file transfer, no shell, and no way to bring the network up from
inside. Half of what the app does talks to that shell.

- **iOS 14:** checkra1n bootstrap + Elucubratus; Cydia works after the
  app's repair (menu → *Repair the package manager* once per image; the
  quick half runs by itself on every start). `firmware.sh` + configuring
  the bootstrap's packages can take minutes.
- **iOS 16:** palera1n rootful 1900 (preferred) or Procursus rootless 1900;
  Sileo 2.5.1 / Zebra 1.1.30. Cydia does not apply past 14.
- **The host phone is never jailbroken.** The jailbreak lives entirely
  inside the emulated iPhone 11. The real device stays stock iOS 27.

## 5. Using it

- The disc button opens everything: view (screen / terminal), start/stop,
  patches and packages, files, device buttons. Drag it wherever you like.
- **Files:** *Send a file to the guest* lands it where the guest's Files
  app can see it. *Install an .ipa in the guest* installs an app from a
  file on the phone (App Store apps will install and die on launch —
  FairPlay; only sideload-distributed apps work).
- **Apps and packages** under *Patches*: app catalogue (DolphiniOS,
  Taurine, iSH, Provenance for an iOS 14 guest), package manager
  (bingner, BigBoss, Chariz, Havoc, Filza repos).
- **Shell:** the terminal's *Shell* tab opens a shell over the guest's
  console; it waits for the bootstrap's bash, which can take minutes on a
  phone.
- **Settings:** cores, memory, translator buffer (raise to 256 MB for the
  best frame rate), screen, terminal, network, language, diagnostics.

## 6. Troubleshooting

See `TROUBLESHOOTING.md` (upstream) and `RESTORE-FINDINGS.md`. The app keeps
`emulator.log`, `emulator.prev.log`, and `guest-console.log` in its folder
in Files — attach them to any bug report.

Common traps: a path with a space in it will not survive a long console
command; the console has no flow control; the guest sometimes drops its own
network after using it (bring it back up from the menu).
