# NixOS migration — research (2026-09-02, updated 2026-10-08)

A future migration from Debian to NixOS is planned. Below is what was
found and an estimate of how hard it would be to port our fixes. The
migration itself has not started; this is research only.

## Update (2026-10-08): a better option appeared

**[fstanis/chuwi-minibook](https://github.com/fstanis/chuwi-minibook)**
(the same repo whose `minibook_ec` module we already tried for keyboard
backlight, see TODO-BUGS.md) now has an **official, actively maintained
NixOS flake** (PR #25, merged). This looks preferable to the knoopx
option below (archived 2026-02-20, read-only).

Hook-up — one line in `flake.nix`:
```nix
inputs.chuwi-minibook.url = "github:fstanis/chuwi-minibook";
# modules = [ chuwi-minibook.nixosModules.default ./configuration.nix ];
```

What the module provides out of the box: touchscreen fixes, MiniBook
EC/DPTF support, I2C error handling, tablet mode + automatic screen
rotation, MiniBook thermald, Panel Self Refresh workaround, **kernel
panel rotation**, diagnostic tools. VBT patching and Mutter integration
are optional.

Important: the default screen rotation configuration in their docs —
```nix
hardware.chuwi-minibook.kernelPanelOrientation = {
  connector = "DSI-1";
  orientation = "right_side_up";
};
```
**matches literally** our own hand-reverse-engineered GRUB parameter
(`video=DSI-1:panel_orientation=right_side_up` in `install.sh`, step
3/10) — good independent confirmation that our fix was correct and that
this module was written/tested on the same physical panel.

The same limitation applies as with `fstanis/chuwi-minibook`/`minibook_ec`
on Debian (see TODO-BUGS.md): the project officially targets **N100/
N150** (Alder Lake-N) — "If you have tested this on a different MiniBook
variant... please open an issue". Ours is Raptor Lake-U (U300) — a
different board revision. EC-dependent features (keyboard backlight via
`minibook_ec`) did not work on Debian for us already (wrong register
offsets), and on NixOS it is the same code — most likely the same
problem will reproduce. But kernel-level things (panel rotation, DSI)
do not depend on EC registers and should work the same on any revision.

## Original research (2026-09-02)

## Ready-made Nix modules for this hardware

**[knoopx/nix-chuwi-minibook-x](https://github.com/knoopx/nix-chuwi-minibook-x)**
— NixOS + Home-Manager module for Chuwi MiniBook X.

- **Archived by the author 2026-02-20** (read-only; fork for changes).
- **Marked DEPRECATED** in its README — the author recommends
  `services.iio-niri` + `hardware.sensor.iio.enable`, i.e. the
  functionality already landed upstream in nixpkgs.
- In Credits: *"Upstream userspace daemon and kernel module:
  [rhalkyard/minibook-dual-accelerometer](https://github.com/rhalkyard/minibook-dual-accelerometer)"*
  — **this is the same upstream project** from which we took
  `angle-sensor` (see `configs/usr/local/sbin/angle-sensor`, copyright in
  the file header) and the module is named exactly the same —
  `chuwi-ltsm-hack` (see `configs/src/chuwi-ltsm-hack/`).
- Provides `mountMatrix` for specific board revisions:
  - N150 (default) = `1,0,0;0,1,0;0,0,1` — **matches** what we
    empirically use in `configs/etc/udev/rules.d/70-sensor-chuwi-u300.rules`
    (identity matrix), but ours has not been strictly verified for
    correctness either (see TODO-BUGS.md, the `ACCEL_MOUNT_MATRIX`
    item).
  - N100 = `0,-1,0;1,0,0;0,0,1` — different.
  - Ours is the Raptor Lake-U variant, yet another board revision, and
    may need its own verification/third matrix.
- Out of the box: DKMS build of the module, udev rules for
  accelerometers, systemd services (system one detects mode, user one
  handles auto-rotation), troubleshooting script
  `minibookx-troubleshoot`.

**⚠️ Limitation**: the new `services.iio-niri` is built for **niri**
(Wayland compositor). We run i3/X11 — so either use the DEPRECATED
version of the flake as is (compositor-agnostic; rotation commands are
configured manually for xrandr), or rewrite the integration for X11
ourselves, or (if we decide to move to niri at the same time) use the
new default path.

Related projects for this hardware (not NixOS, but the same circle of
hacks, may be useful as reference during migration):
[petitstrawberry/minibook-support](https://github.com/petitstrawberry/minibook-support),
[greymouser/minibook-x-tools](https://github.com/greymouser/minibook-x-tools),
[fstanis/chuwi-minibook](https://github.com/fstanis/chuwi-minibook) (see
also TODO-BUGS.md — we already tried the `minibook_ec` module from there
for keyboard backlight; it didn't work on our revision).

## Migration complexity by part

| What | Difficulty | Why |
|---|---|---|
| i3/lightdm/rofi/zsh/oh-my-zsh/powerlevel10k/Firefox policies | Easy | All exist in nixpkgs/home-manager as ready modules, 1:1 declarative equivalent |
| GRUB parameters (DSI fix `drm.debug=0x1e`, `button.lid_init_state=ignore`) | Easy | `boot.kernelParams = [...]` — trivial |
| Tablet mode (accelerometers, LTSM) | Medium | Infrastructure already exists (same upstream module), but mountMatrix needs checking for our board revision and the X11 integration needs adapting instead of niri |
| systemd services (angle-sensor, lid-lock-suspend, workspace-swipe) | Easy-medium | Our Python scripts are simply wrapped in `systemd.services.*` + `environment.systemPackages`, logic unchanged |
| F-row bindings, brightness-step, i3lock | Easy | Pure file-content port; i3 config is not NixOS-specific |
| F5 keyboard backlight (unsolved) | Same as before | Not solved on Debian either — NixOS won't make it easier or harder |
| DSI screen race workaround in our exact form | Easy | Just a boot parameter, not a kernel patch |

## Conclusion

Migration is realistic; no reverse engineering from scratch is needed —
the riskiest part (accelerometers/tablet mode) is already normalized for
Nix by someone else. **Start with `fstanis/chuwi-minibook`** (current,
merged PR, same author as the familiar `minibook_ec`) — not the archived
`knoopx` flake. The main decision to make in advance is whether to stay
on i3/X11 (both flakes allow it, kernel panel rotation is
compositor-agnostic) or move to niri/GNOME along with NixOS (then
Mutter/SensorProxy integration is available out of the box).
