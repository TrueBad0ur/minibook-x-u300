# Chuwi MiniBook X (U300) on Debian

Setting up Debian 13 (Trixie) on a Chuwi MiniBook X, U300 variant
(Intel Raptor Lake-U, 5 cores / 6 threads — not the more common and
better documented N100/N150).

## Quick start (clean Debian → working machine)

```bash
git clone <this repo>
cd minibook
sudo bash install.sh
```

See the `install.sh --help` comment at the top of the file and
`TODO-BUGS.md` before relying on tablet mode in daily use — there are
still open tablet/touch issues listed there.

## Repository layout

- `install.sh` — single from-scratch installer (network → apt mirror →
  display fix → tablet mode → i3 desktop → reboot).
- `configs/` — all files that `install.sh` deploys to the system, mirrored
  to their real paths (`configs/etc/...` → `/etc/...`, `configs/usr/...` →
  `/usr/...`), plus `configs/src/` (sources built locally: kernel module,
  greeter, VBT builder `vbt/build_vbt.py`) and `configs/doc/` (reference
  material not installed to the system).
- `TODO-BUGS.md` — known open bugs.

## Update 2026-12-18: new U300 fixes

Based on the [ArchWiki Chuwi MiniBook X U300](https://wiki.archlinux.org/title/Chuwi_MiniBook_X_U300) and [ishad0w/minibookx-ctl](https://github.com/ishad0w/minibookx-ctl):

- **Display, VBT 60 Hz:** confirmed cause of `DSI link not ready` — at
  50 Hz LINK_READY prepares in ~2.6–2.8 ms against the i915 2.5 ms
  timeout; at 60 Hz — ~2.25 ms. `install.sh` now builds
  `chuwi-u300-60.bin` from the local VBT via
  `configs/src/vbt/build_vbt.py` (verifies the specific panel's sha256),
  installs it to `/usr/lib/firmware/i915/`, adds the hook
  `/etc/initramfs-tools/hooks/minibookx-vbt` and the parameter
  `i915.vbt_firmware=i915/chuwi-u300-60.bin`. `drm.debug=0x1e` is kept
  for now as a safeguard for the first boots. Upstream
  [i915#17407](https://gitlab.freedesktop.org/drm/i915/kernel/-/work_items/17407) is still open.
- **Fan:** `minibookx-ctl` v0.2.0 (`balance` profile) controls EC PWM and
  stops the fan at idle. This repo installs it with `--no-tablet`:
  tablet mode stays on `chuwi-ltsm-hack` + `angle-sensor` (LTSM
  physically disables the keyboard/touchpad, independent of the DE).
- **Video:** installed `intel-media-va-driver`, `vainfo`,
  `mesa-vulkan-drivers`.
- **Accelerometers:** the udev rule was moved from fragile
  `i2c-N`/`iio:deviceN` names to stable ACPI/PCI IDs
  (`i2c-MDA6655:00` for the lid, `*-0015` on `0000:00:15.3` for the
  base).
- **Correct kernel parameter:** `button.lid_init_state=ignore` (instead
  of the typo `button.lidinitstate=ignore`).

## Hardware

- Chuwi MiniBook X, "U300 16GB 512GB" variant (not N150 — verify with
  `lscpu`: should be 5 cores / 6 threads)
- 10.51" 1920×1200 DSI panel, physically mounted sideways
- Convertible/360° foldable into tablet mode, **two** accelerometers on
  the board (lid and base)
- Wi-Fi: Intel Wi-Fi 6 AX101 (`iwlwifi`) — works out of the box, firmware
  loads without issues

## Display: gray/color stripes (i915, DSI panel)

**Symptom:** when booting with `i915` active, the screen turns into
checkerboard/color flickering stripes. The console is alive, just
visually broken.

**Cause:** the error source is in kernel 6.12 —
`drivers/gpu/drm/i915/display/icl_dsi.c`, function
`gen11_dsi_enable_transcoder()` waits up to 2500 µs for the `LINK_READY`
bit in `DSI_TRANS_FUNC_CONF`, times out, prints
`*ERROR* DSI link not ready` to `dmesg`, but **does not stop**
initialization — the transcoder starts feeding pixels into the DPHY
before it has synchronized with the panel.

This is **not** the same bug documented online for N100/N150
(`github.com/sonnyp/linux-minibook-x`, `vmunoz82/chuwifix`) — that one
is about the DSI clock lane staying in high-speed when transitioning to
low-power (shows up on resume/suspend), fixed upstream in kernel 6.8.4.
Our issue happens on **cold boot**, and this is **RPL-U** (display
version 13.00), not Alder Lake-N — an undocumented race specific to
this chip.

**Workaround (empirical, reproduced reliably many times):**
```
fbcon=rotate:1 video=DSI-1:panel_orientation=right_side_up drm.debug=0x1e log_buf_len=4M
```
`drm.debug=0x1e` technically just enables verbose logging, but the
printing delay masks the race. `log_buf_len=4M` keeps the verbose log
from overflowing the kernel ring buffer. Don't drop `drm.debug=0x1e`
without retesting across several consecutive reboots — without it the
failure reproduces almost every time. `install.sh` sets this
automatically.

**Login screen (lightdm greeter):** separate X11 session, kernel
parameters don't apply to it — rotation is set through
`display-setup-script` (`configs/usr/local/bin/lightdm-rotate.sh`,
`configs/etc/lightdm/lightdm.conf.d/60-rotate.conf`).

## Tablet mode (folded to 360°)

### How the hardware works

The board physically has **two accelerometers** (lid + base), but Linux
only sees the first one by default — not because the sensor is missing,
but because of an ACPI firmware quirk:

- The DSDT has ONE `ACMG` device (`_HID "MDA6655"`, `_DDN
  "Accelerometer with Angle Calculation"`), but with **two**
  `I2cSerialBusV2` resources at the same address `0x15` — one on
  `\_SB.PC00.I2C1`, the other on `\_SB.PC00.I2C3`. See
  `configs/doc/DSDT-ACMG-excerpt.dsl`.
- During automatic ACPI enumeration the kernel instantiates a client
  only for the first resource.
- On this machine `I2C1` = `i2c_designware.1` = Linux `i2c-2` (already
  taken), `I2C3` = `i2c_designware.3` = Linux `i2c-4` (free, needs to be
  created manually via a udev rule).
- The same DSDT has the `LTSM(Arg0)` method (0 = laptop, 1 = tablet):
  it writes the EC register `KBCD` (disables keyboard+touchpad) and
  triggers `SPC0`, making the firmware emit the standard HID
  tablet-mode-switch event. This is the same mechanism Windows uses.

Existing MiniBook X tools from the internet (`chuwi-tablet`,
`minibook-x-tools`) target the N150 and don't match our bus numbers
1:1 — the working driver is adapted from
[rhalkyard/minibook-dual-accelerometer](https://github.com/rhalkyard/minibook-dual-accelerometer)
("hack-driver" variant, DKMS, no kernel rebuild) for our bus numbers.

### What this provides

- `configs/src/chuwi-ltsm-hack/` — kernel module (DKMS) that exports
  `/sys/bus/acpi/devices/MDA6655:00/chuwi_ltsm_hack` — writing `0`/`1`
  calls `LTSM(0)`/`LTSM(1)`.
- `configs/etc/udev/rules.d/70-sensor-chuwi-u300.rules` — creates the
  second accelerometer on `i2c-4` at boot, labels both
  (`ACCEL_LOCATION=display|base`, `ACCEL_MOUNT_MATRIX=...`).
- `angle-sensor.service` (python3, numpy, pyudev) — computes the
  **physical opening angle** `theta` from the two accelerometers
  (0° closed, ~70–140° laptop, 180° flat, 360° folded tablet) and calls
  `chuwi-tablet-control` on LAPTOP↔TABLET transitions.
  `TABLET_ANGLE=200` — tablet mode already engages at 200° (stand/tent
  or on your lap without a stand), but never while closing (<180°);
  `TABLET_EXIT_ANGLE=185` — folding back below 185° returns to LAPTOP
  (at 180° flat the keyboard works again). Settings in
  `configs/etc/sysconfig/angle-sensor`: upstream's default sensitivity
  thresholds (`TILT_THRESHOLD=20`, `JERK_THRESHOLD=6`) assume folding on
  a desk — folding in your hands filtered almost everything out as
  "shake". Raised to 75/35.
  Also added a custom `--confirm-count` (our change, not upstream):
  state changes don't apply on a single reading but require
  confirmation — with an adaptive threshold
  (`required_confirmations()` in `angle-sensor`): if the angle is
  clearly deep inside one zone, one reading is enough (~0.2 s reaction);
  near a threshold boundary (where bounce occurs right after a real
  fold) all `CONFIRM_COUNT` consecutive readings are required (now
  4×0.2 s ≈ 0.8 s).
- `chuwi-tablet-control` — augmented with a **2-second debounce**:
  calling `LTSM` too often in a row makes the EC "hang" and requires a
  reboot. The upstream script has no debounce — this is our change.
  **Important:** the debounce **defers** a skipped call (background
  `sleep` + retry via `exec "$0"`) instead of dropping it — dropping it
  could desync the real EC state from what the daemon thinks (keyboard
  left disabled). It also runs `release-stuck-keys` after every call
  (see below).
- `configs/usr/local/sbin/release-stuck-keys` — the EC cuts keyboard
  matrix scanning at the exact moment `LTSM` is called; if a key is
  physically held at that moment, its release scancode is lost and X11
  repeats the character forever. A python3 script (stdlib only) reads
  the held-key bitmap via the `EVIOCGKEY` ioctl and writes synthetic
  releases **directly to the same `/dev/input/eventN`** (like
  `evemu-event ... --value 0`) — trying a separate `/dev/uinput` device
  didn't work because X11 did not consider it the same device and did
  not reset autorepeat.
- Desktop shortcut "Tablet Mode Toggle" — manual toggle that bypasses
  the accelerometers (`configs/usr/local/bin/chuwi-tablet-toggle`).

Works independently of the chosen DE/WM — all logic lives at the
systemd/udev/kernel level.

**Open bugs — see `TODO-BUGS.md`.**

## Desktop: i3 (previously KDE Plasma, LXQt+labwc)

Final choice — a minimalist stack modeled after a personal NixOS config
(https://github.com/TrueBad0ur/nixosconfig/tree/main/thinkpadx200s_config):
`i3` + `lightdm` + `lightdm-tiny-greeter` (built from source, no Debian
package) + `rofi` + `i3status` + `i3lock` (+ `xss-lock`).

Specifics for our display (not in the original config):
- DSI panel rotation: `exec xrandr --output DSI-1 --rotate right` in
  `/etc/i3/config`. In tablet mode (`angle-sensor` `TABLET`, physical
  opening angle `theta >= 200°`) `chuwi-tablet-control` calls
  `/usr/local/sbin/rotate-display tablet` — the panel switches to
  `--rotate left` (180° from the normal landscape orientation) and the
  touch matrix changes to `0 -1 1 1 0 0 0 0 1`. On `LAPTOP`/`CLOSED`
  the same script restores `right` and the original matrix. The manual
  `chuwi-tablet-toggle` now also goes through `chuwi-tablet-control`
  (debounce + `release-stuck-keys` + rotation).
- Touchscreen calibration: X11, unlike Wayland, **does not** adjust
  touch rotation automatically on `xrandr --rotate` — the transformation
  matrix must be set manually:
  ```
  exec --no-startup-id xinput set-prop "NYM 869B-E112" "Coordinate Transformation Matrix" 0 1 0 -1 0 1 0 0 1
  ```
  If the rotation direction ever changes, the matrix must change too
  (both matrices — for `right` and `left` — live in
  `/usr/local/sbin/rotate-display`).
- `intel_backlight` instead of `acpi_video0` in `i3status.conf` (the
  original config was written for a ThinkPad with a different path).

### Why not KDE Plasma or LXQt+labwc

**KDE Plasma** — fully works (orientation, touch, tablet mode), but too
heavy.

**LXQt on Wayland (labwc)** — didn't take off. `lxqt-panel` formally
created a valid `wlr-layer-shell` surface (verified via
`WAYLAND_DEBUG=1`: the whole protocol exchange, including
`attach`/`commit` of the buffer, was healthy), but the compositor never
put it on screen — looks like a bug in the labwc + our DRM path combo
(possibly a conflict with `WLR_DRM_NO_ATOMIC=1`, enabled to work around
the DSI race during labwc modeset — not fully investigated). Normal
windows (verified with `qterminal`) rendered fine, with correct
orientation. Also hit `Failed to bind socket @/tmp/.X11-unix/X0`
(Xwayland conflict with the lingering greeter X11 session on the
neighboring VT) and `Failed to parse EDID` (expected for a cheap DSI
panel) — both non-fatal, but worth knowing.

**LXQt on X11** also came up (needs `openbox` as WM) and worked, but
since we had to assemble the WM by hand anyway, we decided to move
straight to the battle-tested i3 config.

**Pitfall while cleaning up KDE→LXQt→i3:** after `apt purge` +
`autoremove`, at one point the X server itself was removed
(`xserver-xorg-core` fell into the automatic-removal cascade) —
`lightdm` could not start (`Can't launch X server X, not found in
path`). If you see that error — `apt install xserver-xorg
xserver-xorg-video-intel xserver-xorg-input-libinput`.

## Network

`deb.debian.org`/`security.debian.org` go through Fastly CDN and are
throttled in Russia (throttling of all international traffic at the
ISP border, not a per-domain block) — down to a few KB/s and timeouts.
`mirror.yandex.ru` is orders of magnitude faster (measured: ~20 MB/s
vs ~0.5 MB/s). `install.sh` switches `sources.list` automatically.

By default `install.sh` does not change DNS servers from DHCP. If you
need an explicit resolver list (for example, a local cache), pass it
through the environment: `DNS_SERVERS="1.1.1.1 8.8.8.8" sudo -E bash
install.sh`.

Previously there was also a duplicate-IP bug on `wlo1` (two DHCP
clients — a forgotten `dhcpcd` from temporary USB-modem setup plus
NetworkManager) — fixed by removing `dhcpcd`. On a clean system this
should not recur (`install.sh` doesn't use `dhcpcd` at all).

## Folding to 360° touches the Lid Switch and power button

Physically folding into tablet mode on this convertible trips both the
ACPI Lid Switch and the power button (located right next to the hinge)
— `systemd-logind` reacts to them with suspend/poweroff right in the
middle of folding by default. `install.sh` (step 5/8) sets
`HandleLidSwitch=ignore` and `HandlePowerKey=ignore` (short press),
leaving `HandlePowerKeyLongPress=poweroff` for deliberate shutdown.

## Sleep, lid and screen locking

`lid-lock-suspend` (launched from `/etc/i3/config`) handles closing the
lid: 3 s after a stable SW_LID closed — `i3lock`, another 30 s later —
`systemctl suspend`. The EC firmware is not SW_LID compliant and
sometimes emits a bogus SW_LID open while the lid is physically closed
(confirmed 2026-12-19 10:49:03), so open events are confirmed via the
two accelerometers (dot ~ +1 — lid closed or folded 360°, < 0.7 —
laptop open); a bogus open does not cancel suspend.

`angle-sensor` enters `TABLET` only on the folded side past 180°
(`theta >= 200°`, see `TABLET_ANGLE`): otherwise on a slow lid close it
managed to set EC `LTSM=1`, after which the EC stopped reporting `lid
closed` (laptop never slept). Closing (<180°) does not enter that zone;
the 360° tablet and stand/tent mode (200–340°) do.

On resume and lid open, `lid-lock-suspend` listens for logind
`PrepareForSleep(false)` and runs `xset dpms force on` — otherwise the
DSI panel stays in DPMS off until the first keypress. If resume
happens with the lid closed, the screen only lights up when the lid is
physically opened (detected via accelerometers).

The only locker is `i3lock` via `/usr/local/sbin/screen-lock` (single
instance for `mod+l`, `xss-lock --transfer-sleep-lock` and
`lid-lock-suspend`, properly closes the sleep-lock fd). `light-locker`
is hidden via `~/.config/autostart/light-locker.desktop`: with LightDM
it switches to the greeter on VT8 (login screen instead of lock screen)
and starts a second Xorg. `xscreensaver` is not used.

## Keyboard layout

us/ru, CapsLock toggles layout (`grp:caps_switch`) — modeled after the
user's personal NixOS config
(https://github.com/TrueBad0ur/nixosconfig/tree/main/thinkpadx200s_config).
`/etc/default/keyboard` (`configs/etc/default/keyboard`) + a duplicate
`setxkbmap` in `/etc/i3/config` in case X doesn't pick up the system
default by itself.

## Applications: Throne (AmneziaWG + V2Ray/Xray), Telegram Desktop, Handy

**Throne** (https://github.com/throneproj/Throne) — continuation of
NekoRay/NekoBox after its 2024 EOL. The only Linux GUI client found
that supports both AmneziaWG and Xray/V2Ray (vless/vmess/ss/trojan) in
one app, with a normal `.deb` and tray icon (needs `tray_output
primary` in `/etc/i3/config`, already enabled — it used to be `None`).
`install.sh` pulls the latest release via GitHub API
(`.../releases/latest`, asset `*-debian-amd64.deb`, not
`*-system-qt-*.deb` — that one requires system Qt6, which may not be
installed). Profiles (vless://, vmess://, AmneziaWG configs, etc.) are
added manually via Program → import — they are personal/secret and not
stored in the repo.

**Telegram Desktop** — no official `.deb` for Debian trixie (the
`telegram-desktop` package disappeared from the repos). `install.sh`
downloads the official static binary from
`https://telegram.org/dl/desktop/linux` and unpacks it to
`/opt/Telegram` (no Flatpak sandbox: it used to be a Flathub Flatpak,
but `bwrap`+portals caused >15 s startup delays); the `.desktop` file is
installed from `configs/usr/share/applications/Telegram.desktop`.

**AmneziaWG in Throne:** not a separate profile type in the "New
Profile" list — it is an option (`enable_amnezia`) inside the
**WireGuard** profile editor (Jc/Jmin/Jmax/S1-S4/H1-4 fields are
there). Confirmed in Throne sources
(`include/configs/outbounds/wireguard.h`) and the project README. Easy
to miss if you're looking for a separate "AmneziaWG" button.

**Tun Mode in Throne** runs `chown root:root` + `chmod u+s` on its
helper (`ThroneCore`) via `pkexec` on first enable, but in Throne
itself this fails with code `32512` (`127<<8`, i.e. "command not
found") even when `pkexec`/`chown` are definitely in `PATH` — looks
like an app bug, not environment (root cause not investigated).
`install.sh` works around it — installs `ThroneCore` as `root:root` +
`setuid` right away, so the binary elevates itself on startup and
Throne doesn't need `pkexec` for Tun Mode at all.

**Handy** (https://github.com/cjpais/Handy) — voice input/dictation
with a `Recording` overlay. `install.sh` grabs the latest
`*_amd64.deb` from GitHub releases. On X11 `gtk-layer-shell` is
unavailable and Handy draws a plain 266×50 window titled `Recording`;
`/etc/i3/config` makes it floating (`for_window [title="^Recording$"]
floating enable, border none`), and `picom -b` is started for
transparent background (`configs/home/.config/picom.conf`: `backend =
"xrender"; vsync = false;` — the working option on the DSI panel).
Autostart of picom via `/etc/xdg/autostart/picom.desktop` is hidden by
the user-level `~/.config/autostart/picom.desktop` (`Hidden=true`) so
dex doesn't start a second compositor. Handy settings
(`~/.local/share/com.pais.handy`) are personal and not stored in the
repo.

## Touchpad and PolicyKit

Out of the box this touchpad has **tap-to-click** and **natural
scrolling** disabled — enabled via a `libinput` InputClass in
`/etc/X11/xorg.conf.d/40-libinput-touchpad.conf`
(`configs/etc/X11/xorg.conf.d/`), not via `exec xinput` in i3.conf —
more reliable this way, applied by Xorg itself at startup.

`lxpolkit` (lightest available PolicyKit agent, no heavy DE
dependencies) — autostarts in `/etc/i3/config`. Without it `pkexec`
(needed e.g. by Throne for Tun Mode) cannot show the graphical password
prompt and silently fails.

## rofi/drun doesn't find Flatpak apps (Alt+D)

lightdm/i3 don't read `/etc/profile.d/*.sh` (login shells only) — which
is exactly where flatpak puts its script adding
`/var/lib/flatpak/exports/share` to `XDG_DATA_DIRS`. Because of that
the graphical session never saw flatpak apps (Telegram wasn't found in
Alt+D search) even though the `.desktop` file existed.
`/etc/environment` is read by PAM for **any** session, including
graphical — so `XDG_DATA_DIRS` was added there explicitly (`install.sh`,
step 7/10). Relogin required for it to apply.

## zsh + oh-my-zsh

Modeled after the NixOS config (partially): `oh-my-zsh`, plugins `git`,
`sudo`, `zsh-autosuggestions`, `zsh-syntax-highlighting` (the last two
cloned directly into `custom/plugins/`; in NixOS these were separate
system toggles `programs.zsh.autosuggestions`/`syntaxHighlighting`,
here simpler via oh-my-zsh plugins). Theme — **powerlevel10k**, not
`dieter` as written in the committed `configuration.nix` — the actual
shell used diverged from the pushed config, so we installed what the
user really uses. Needs a Nerd Font for p10k icons — Debian has no such
package, so pull the 4 MesloLGS NF files directly from the
powerlevel10k-media repo, plus set it in
`~/.config/alacritty/alacritty.toml` (otherwise Alacritty won't pick it
up and shows "tofu" boxes instead of icons). On first zsh launch p10k
starts its configuration wizard (`~/.p10k.zsh` is created
interactively, not seeded).

`neofetch` is archived upstream and absent from Debian trixie — use
`fastfetch` (already installed) instead. Not ported:
`nixos-rebuild`/generations aliases (not applicable to Debian) and the
multi-monitor `display` alias (was for a specific ThinkPad + external
monitor; we have one non-removable DSI panel).

## Workspaces: autostart + correct assignment

`assign` with named workspaces like `"1:Alacritty"` **does not match**
what `workspace number $ws1` resolves (`$mod+1`, where `$ws1="1"`) —
those are two different workspaces for i3. Fixed: `assign` now targets
`$ws1`/`$ws2`/`$ws3` directly. Also terminal/Firefox/Telegram were
not autostarted at all (they only moved to the right workspace if
opened manually) — added `exec` for each at session start; `assign`
places them on their workspaces regardless of which workspace is
active at launch.

**Important:** `i3-msg restart` keeps layout/workspace names and does
**not** re-run normal `exec` (only `exec_always`) — test autostart with
a full relogin (`systemctl restart lightdm` or log out), not `restart`.

## Firefox: policies (AI, telemetry, Pocket, sponsored junk)

`configs/etc/firefox-esr/policies.json` → `/usr/lib/firefox-esr/
distribution/policies.json` — enterprise policy instead of `user.js`:
applied system-wide, all `Preferences` have status `locked` (can't be
accidentally toggled back via UI, verified on `browser.ml.enable` in
`about:config` — locked with a padlock icon).

Disabled:
- all AI features (`browser.ml.*`, `extensions.ml.enabled`,
  `browser.tabs.groups.smart.*`, `browser.search.visualSearch.*`) —
  based on https://www.askvg.com/how-to-disable-and-remove-all-ai-features-in-mozilla-firefox/
  (askvg itself returns 403 to bots; list cross-checked against two
  independent sources covering the same article)
- telemetry/coverage/ping-centre (`toolkit.telemetry.*`,
  `datareporting.*`, `toolkit.coverage.*`)
- Normandy/Shield studies (`app.normandy.*`, `app.shield.optoutstudies.*`)
- crash reporting (`breakpad.reportURL`, `browser.crashReports.*`)
- Pocket, sponsored new-tab tiles, sponsored address-bar suggestions
  (`DisablePocket`, `browser.newtabpage.activity-stream.showSponsored*`,
  `browser.urlbar.suggest.quicksuggest.*`)

## Firefox: horizontal tab bar hidden (Sidebery)

`configs/firefox-chrome/userChrome.css` → `~/.mozilla/firefox/
<profile>/chrome/userChrome.css` for every profile found
(`*.default*`) — `#TabsToolbar { visibility: collapse }` + negative
`margin-top` on `#nav-bar` to reclaim the freed space. Sidebery is
used (vertical tabs in the sidebar), the second top tab bar isn't
needed. Requires
`toolkit.legacyUserProfileCustomizations.stylesheets=true` — already
enabled via `policies.json` above (unlocked, can be turned off manually
in `about:config` if you change your mind).

**Limitation:** Firefox creates the profile lazily on first launch — if
Firefox was never launched when `install.sh` ran, there is nowhere to
apply `userChrome.css` and the step simply finds nothing. Re-run
`install.sh` after the first Firefox launch if that happens on a clean
install.
