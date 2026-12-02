# Guest matrix — iPhone 11 (T8030 / A13, `iPhone12,1`)

Sources: Inferno guide + `RESTORE-FINDINGS.md` (MakrSas, tested on a Mac
stand) + UltraFEmotes/iPhone-VM `HANDOFF.md` (Mac app, tested iOS 14 only).
**Only iOS 14.0 beta 5 is tested end to end.** Everything else is
experimental until a real boot proves it. IPSW firmware is downloaded from
Apple on user request — never bundled in this repo.

## The table

| Guest iOS | IPSW build | SEP override | Kernel / restore path | Jailbreak bootstrap | Status |
|---|---|---|---|---|---|
| **14.0 beta 5** | 18A5351d | SEP 14 (default) | research kernelcache; restore via companion VM **or** `netlab/muxd.py` (no companion needed) | checkra1n bootstrap / Elucubratus; Cydia works with the app's root-helper repair | **TESTED** — boots, home screen, Cydia, shell, network |
| **15.0** | 19A346 | SEP 15 (`-DSEP_USE_VERSION_OVERRIDE=15`, own engine build) | research kernelcache | serial root shell per iPhone-VM handoff; Elucubratus + Zebra install path untested | experimental — never set up end to end |
| **16.0** | 20A362 | SEP 16 (own engine build) | research kernelcache | palera1n **rootful** bootstrap 1900 (`static.palera.in/bootstrap-1900.tar.zst`: bash, apt, `prep_bootstrap.sh`, repo `strap.palera.in`); or Procursus 1900 **rootless** (`/var/jb`); Sileo 2.5.1, Zebra 1.1.30, uikittools | **FIRST ATTEMPT** — unproven; see the 16.6.1 blocker below |
| **16.6.1** | 20G81 | SEP 16 | restore ramdisk **hangs before USB** (see below) | same palera1n 1900 bootstrap as 16.0 | **BLOCKED at restore** on the tested stand |
| **17.0** | 21A329 | SEP 17 (own engine build) | research kernelcache | no bootstrap verified; serial root shell only claimed for iOS 14/15 | experimental — SPRR bug (Inferno #216, open) |
| **18.0** | 22A3354 | SEP 18 (own engine build) | **does not restore**: ramdisk aborts on `multi-touch update failed with code 0x1` | — | removed from iPhone-VM manifest; do not attempt |
| **18.5** | 22F76 | SEP 18 (own engine build) | IPSW ships OS as `.dmg.aea` (6.4 GB); needs the precache path | none verified | experimental, **stretch only** — Inferno devs: "only iOS 18.5 booting", "still has many issues", memory corruption reported |

## Why 16.0 first (not 16.6.1, not 18.5)

- 16.0 is the earliest 16.x with a SEP override engine and a known jailbreak
  bootstrap, and it predates whatever changed in 16.6.1's restore ramdisk.
- 16.6.1 was tested on the stand and **hangs**: the restore ramdisk loads,
  the kernel lives, `launchd` starts — then nothing. `restored_external`
  never prints, USB never comes up. QMP stack-walk showed `dyld` spinning
  forever in `reloadFSInfos → getfsstat64`: the second `getfsstat` call
  stably returns a different filesystem count than the first, so dyld
  retries forever, before `main`. Control run: the iOS 14 ramdisk on the
  same stand, same `muxd`, same TCG reaches `waiting for host` in 6 seconds.
  Suspect: the APFS emulator patches (`bypass root authentication`,
  `allow mounting root as R/W`, `bypass root hash authentication`,
  `disable APFS snapshots` in `hw/arm/kernel_patches.c`) — to be tested one
  at a time. It is **not** a signing problem (cdhashes are in the ramdisk
  trustcache) and not a threading problem (MTTCG on, 4 CPU threads).
- 16.6.1 under HVF also panics (`GENTER` undefined instruction) because the
  PPL-neutralising kernel patches were not found for that build — irrelevant
  on an iOS host (no HVF there), but it shows how version-specific the
  patches are.
- 18.5 is the only 18.x that boots at all, and only with issues. Attempt it
  only after 16.0 (or 14) is solid.

## What each version needs (files, from the IPSW)

Per guest, from that version's IPSW `BuildManifest.plist`:

- `kernelcache.release.iphone12b` (research kernelcache where shipped)
- `Firmware/all_flash/DeviceTree.n104ap.im4p`
- `Firmware/038-*.dmg.trustcache`
- `sep-firmware.n104.RELEASE.new.img4` (SEP firmware, decrypted with the
  build's SEP keys — public on The Apple Wiki for iPhone 11, builds 13.0–27.0 —
  and repacked under the forged SEP ticket from ChefKiss's `ticket.shsh2`)
- `AppleSEPROM-Cebu-B1` (SEP ROM), `root_ticket.der`
- `root.qcow2` (restored disk; take the qcow2, not the raw 34 GB sparse `root`)
- `syscfg`, `ctrl_bits`, `nvram`, `effaceable`, `panic_log`, `sep_nvram`, `sep_ssc`

SEP version override: Inferno picks the SEP bypass at build time, so each
SEP generation needs its own engine build (`-DSEP_USE_VERSION_OVERRIDE=N`,
`hw/arm/apple-silicon/sep.c` wraps the define in `#ifndef`, default 14).
On the iOS app this means one `libqemu` per SEP generation if we ever ship
16/17/18 engines — v1 ships the SEP 14 engine only, and the 16 attempt reuses
the 14 engine path only if the 16 guest's SEP bypass matches; otherwise a
`build-sep16` engine is a build-time addition, not a runtime switch.

## Jailbreak, per version (guest only, always)

- **14:** checkra1n bootstrap + Elucubratus; Cydia (bingner) works after the
  app's repair (read-only root, missing dpkg DB, no setuid `cydo` — the app
  supplies a root helper). Required, not optional: without bash on the guest
  console there is no file transfer, no shell, no network bring-up.
- **15:** Elucubratus (`apt.bingner.com ios/1700.00`) + Zebra via serial root
  shell; install path untested.
- **16:** palera1n rootful 1900 (preferred: real root, `/bin/bash`,
  `/usr/bin/apt`) or Procursus rootless 1900 (`/var/jb`). Cydia does **not**
  apply past 14 — use Sileo / Zebra.
- **17 / 18.5:** no bootstrap verified. The jailbreak is a bootstrap
  question, not an exploit question — the emulator already strips AMFI,
  trustcache and `pmap_cs`, mounts root read-write, and bypasses activation.

## Attempt order

1. **iOS 14.0b5** — prove the app, JIT, and image pipeline end to end.
2. **iOS 16.0** — first real target. If the restore ramdisk hangs like
   16.6.1 did, the APFS-patch A/B is the next step, not a different version.
3. **iOS 18.5** — stretch only, after 16 works.
4. **iOS 17.0** — after 18.5 or never; SPRR bug is upstream's to fix.
