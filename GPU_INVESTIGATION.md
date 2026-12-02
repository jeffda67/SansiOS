# GPU investigation — Inferno guest on an iOS host

**Verdict: no GPU path exists for v1. CPU JIT + software framebuffer is the
ship; GPU is investigated-and-blocked, not skipped.** Do not claim GPU
acceleration works unless a concrete, buildable path below is proven.

## What the guest's graphics actually are

Inferno's T8030 machine emulates the display with Apple's display pipeline
devices — `apple_displaypipe_v4`, `apple_scaler`, `synopsys_mipi_dsim`
(`hw/arm/t8030.c`, MakrSas/Inferno `ios` branch). The guest's screen is a
framebuffer the app reads directly and draws itself. There is **no GPU
device** in the machine: Apple's AGX GPU is not emulated, and no
`virtio-gpu` / virgl device is wired into t8030.

Checked in the engine source (MakrSas/Inferno `ios` branch, `hw/arm/`,
`hw/display/`): zero hits for `virtio-gpu`, `virgl`, `metal`, `vgpu`,
`reims`. The display path is framebuffer-only by construction.

## Each candidate, honestly

### 1. virtio-gpu / virglrenderer in QEMU

- **Status:** not present in Inferno's t8030 machine and not usable by the
  guest. iOS has no virtio-gpu driver — the guest kernel would need a driver
  for a device Apple never shipped, which means patching iOS itself, not
  QEMU. Even on Linux hosts, virtio-gpu only accelerates guests whose OS
  ships a virtio-gpu driver (Linux, some Windows). iOS does not.
- **Verdict:** blocked — guest-side driver does not exist and cannot be
  added without an iOS graphics-driver project of its own.

### 2. reims-vgpu / metal2vulkan-style translation

- **Status:** no such component exists in either repo (Inferno-iOS,
  iPhone-VM, MakrSas/Inferno). The idea would be: emulate the Apple GPU
  command stream and translate it to host Metal. Nobody has built an AGX
  command-stream emulator for Inferno; the GPU's firmware, command format,
  and memory model are Apple-proprietary and largely undocumented, and the
  guest's GPU firmware runs on the (emulated) SEP/GPU coprocessors.
- **Verdict:** blocked — research project, not a buildable path. There is
  nothing to wire in.

### 3. UTM's SPICE / GL path

- **Status:** UTM on iOS renders guest displays over SPICE, and its GL
  backend needs OpenGL. Inferno for iOS is built with `--disable-opengl`,
  so SPICE has no `gl` option at all — this is exactly what broke
  UltraFEmotes' InfernoPhone iOS attempt: the app emitted
  `-spice ...,gl=off` and QEMU exited with `Invalid parameter 'gl'`.
  Even if SPICE GL worked, it would only accelerate the *transport* of an
  already-rendered framebuffer — the guest still renders in software on
  its emulated CPU, because the guest has no GPU to render with.
- **Verdict:** blocked — no OpenGL in the iOS Inferno build, and SPICE GL
  would not accelerate guest rendering anyway.

### 4. Direct framebuffer (what v1 ships)

- **Status:** works today. The app draws from the emulator's framebuffer
  memory directly (no VNC, no encoding, no socket). Touches map 1:1.
  Measured on a phone: 64 MB translation buffer → 8–11 fps, 256 MB → 21–25
  fps. Only 828×1792 / 752×1336 / 640×1136 panels (a frame row must be a
  multiple of 16 bytes).
- **Verdict:** this is v1. The performance lever is the TCG translation
  buffer size (Settings → Translator), not a GPU.

### 5. ASoftware-style GPU claims

ASoftware iOS (Windows/Android only, no iOS host) renders iOS 16 with the
CPU as well — its own docs call it CPU-drawn. There is no GPU-accelerated
iOS guest anywhere to copy from.

## What would unblock GPU (future work, not v1)

1. An emulated GPU device the iOS guest kernel already has a driver for —
   none exists; Apple GPUs have no public driver model to target.
2. A paravirtual display protocol (like virtio-gpu) plus a guest-side
   driver injected via the jailbreak — a multi-month driver project, and
   it would only accelerate compositing, not 3D, unless the full AGX stack
   were reimplemented.
3. Upstream Inferno gaining any GPU device — watch ChefKissInc/Inferno;
   as of this writing there is none.

## Bottom line for the user

CPU JIT first, both only if a GPU path ever becomes real. On iPhone 15 /
iOS 27, expect a slow phone: minutes to boot, ~20 fps at best with a 256 MB
translation buffer, software rendering throughout. That is the honest
ceiling of every iOS-on-iOS emulator today, including this one.
