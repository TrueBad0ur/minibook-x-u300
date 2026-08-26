#!/bin/bash
# Full setup of a Chuwi MiniBook X (U300) on a clean Debian 13 (Trixie).
#
# Assumes: Debian is already installed, root access is available (via sudo or
# directly), and there is network connectivity (at least via a phone's USB
# modem if there is no network at all yet).
#
# Run:
#   sudo bash install.sh
#
# Idempotent as far as makes sense for a script like this — a re-run should
# not break anything, but is not required to be fast (apt install of
# already-installed packages is a no-op).

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIGS="$REPO_DIR/configs"

log()  { echo -e "\n\033[1;32m==> $*\033[0m"; }
warn() { echo -e "\033[1;33m!! $*\033[0m" >&2; }
die()  { echo -e "\033[1;31mERROR: $*\033[0m" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root (sudo bash install.sh)"
[ -d "$CONFIGS" ] || die "configs/ directory not found next to the script ($CONFIGS)"

SKIP_REBOOT=0
ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --skip-reboot) SKIP_REBOOT=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    *) die "unknown flag: $arg" ;;
  esac
done

confirm() {
  [ "$ASSUME_YES" -eq 1 ] && return 0
  read -r -p "$1 [y/N] " ans
  [[ "$ans" =~ ^[Yy]$ ]]
}

TARGET_USER="${SUDO_USER:-}"
if [ -z "$TARGET_USER" ]; then
  TARGET_USER=$(getent passwd | awk -F: '$3>=1000 && $3<60000 {print $1; exit}')
fi
[ -n "$TARGET_USER" ] || die "could not determine the normal user. Run via sudo from that user."
TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
log "Target user: $TARGET_USER ($TARGET_HOME)"

#############################################################################
log "0/10 Checks"
#############################################################################

grep -qi 'trixie\|13' /etc/debian_version 2>/dev/null || warn "doesn't look like Debian 13 (Trixie) — /etc/debian_version: $(cat /etc/debian_version 2>/dev/null)"

PRODUCT_NAME=$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo "")
if [[ "$PRODUCT_NAME" != *"MiniBook X"* ]]; then
  warn "DMI product_name = '$PRODUCT_NAME', expected 'MiniBook X'."
  warn "This script contains hardcoded values for specific hardware (ACPI ID MDA6655,"
  warn "I2C1/I2C3 = i2c-2/i2c-4 buses, DSI-1 connector, touchscreen 'NYM 869B-E112')."
  confirm "Continue anyway?" || die "aborted by user"
fi

if ! getent hosts mirror.yandex.ru >/dev/null 2>&1; then
  die "no network / DNS does not resolve. Configure networking manually (see README.md) and run the script again."
fi
log "Network is up."

# DNS: don't touch DHCP DNS by default. If you need an explicit resolver list,
# pass it via the environment when starting:
#   DNS_SERVERS="1.1.1.1 8.8.8.8" sudo -E bash install.sh
if [ -n "${DNS_SERVERS:-}" ]; then
  ACTIVE_DEV=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
  ACTIVE_CONN=$(nmcli -t -f NAME,DEVICE connection show --active 2>/dev/null | awk -F: -v d="$ACTIVE_DEV" '$2==d {print $1; exit}')
  if [ -n "$ACTIVE_CONN" ]; then
    nmcli connection modify "$ACTIVE_CONN" ipv4.dns "$DNS_SERVERS" ipv4.ignore-auto-dns yes
    nmcli connection up "$ACTIVE_CONN" >/dev/null
    log "DNS: $DNS_SERVERS ($ACTIVE_CONN)"
  else
    warn "no active NetworkManager connection found — DNS not configured, do it manually"
  fi
fi

timedatectl set-timezone Europe/Moscow
log "Timezone: Europe/Moscow (UTC+3)"

#############################################################################
log "1/10 apt: mirror.yandex.ru"
#############################################################################
# deb.debian.org / security.debian.org go through Fastly CDN and get
# throttled in Russia — up to being unable to download anything at all.
# mirror.yandex.ru is orders of magnitude faster. See README.md.

if grep -q 'deb.debian.org\|security.debian.org' /etc/apt/sources.list 2>/dev/null; then
  sed -i \
    -e 's#http://deb.debian.org/debian/#http://mirror.yandex.ru/debian/#g' \
    -e 's#http://security.debian.org/debian-security#http://mirror.yandex.ru/debian-security#g' \
    /etc/apt/sources.list
  log "sources.list switched to mirror.yandex.ru"
else
  log "sources.list no longer points to deb.debian.org — skipping"
fi

apt-get update

#############################################################################
log "2/10 Base packages"
#############################################################################

apt-get install -y sudo
usermod -aG sudo "$TARGET_USER" || true

apt-get install -y --no-install-recommends \
  build-essential dkms linux-headers-amd64 \
  python3-numpy python3-pyudev python3-gi \
  pkg-config libgtk-3-dev liblightdm-gobject-dev \
  git wget \
  intel-media-va-driver vainfo mesa-vulkan-drivers

#############################################################################
log "3/10 Display: kernel parameters for the DSI panel"
#############################################################################
# History and explanation — README.md, display section.
# In short: the panel is physically mounted sideways, and i915 on this chip
# waits 2500 µs for LINK_READY while at the stock 50 Hz the panel is ready in
# ~2.7 ms. The 60 Hz VBT patch (pixel clock 165920 kHz) reduces readiness to
# ~2.25 ms and removes the cold-boot corruption. build_vbt.py verifies the
# local VBT sha256 and refuses to patch an unknown panel revision.
#
# drm.debug=0x1e/log_buf_len=4M are kept as a safeguard for the first boots;
# after verifying 60 Hz without artifacts and sleep, they should be removed.
#
# button.lid_init_state=ignore — EC firmware is not SW_LID compliant
# ("ACPI: button: The lid device is not compliant to SW_LID." in dmesg):
# without this parameter lid closed events never reach userspace at all
# (needed by lid-lock-suspend, step 6/10). With ignore, the kernel reconciles
# open/closed pairs itself and reliably delivers them.

VBT_OK=0
VBT_SRC="/sys/kernel/debug/dri/0000:00:02.0/i915_vbt"
if [ ! -r "$VBT_SRC" ]; then
  mount -t debugfs none /sys/kernel/debug 2>/dev/null || true
fi
if [ -r "$VBT_SRC" ]; then
  VBT_TMP=$(mktemp -d)
  (umask 077; cat "$VBT_SRC" > "$VBT_TMP/local-u300.vbt")
  if python3 "$CONFIGS/src/vbt/build_vbt.py" \
      --input "$VBT_TMP/local-u300.vbt" --output "$VBT_TMP/generated-vbt"; then
    install -Dm644 "$VBT_TMP/generated-vbt/chuwi-u300-60.bin" \
      /usr/lib/firmware/i915/chuwi-u300-60.bin
    install -Dm755 "$CONFIGS/etc/initramfs-tools/hooks/minibookx-vbt" \
      /etc/initramfs-tools/hooks/minibookx-vbt
    VBT_OK=1
    log "60 Hz VBT built for this panel and installed"
  else
    warn "build_vbt.py rejected the local VBT — keeping 50 Hz"
  fi
  rm -rf "$VBT_TMP"
else
  warn "could not read $VBT_SRC — 60 Hz VBT not installed"
fi

if [ "$VBT_OK" -eq 1 ]; then
  GRUB_PARAMS="fbcon=rotate:1 video=DSI-1:panel_orientation=right_side_up drm.debug=0x1e log_buf_len=4M button.lid_init_state=ignore i915.vbt_firmware=i915/chuwi-u300-60.bin"
else
  GRUB_PARAMS="fbcon=rotate:1 video=DSI-1:panel_orientation=right_side_up drm.debug=0x1e log_buf_len=4M button.lid_init_state=ignore"
  warn "60 Hz VBT unavailable — keeping the old drm.debug=0x1e workaround"
fi
if ! grep -q "GRUB_CMDLINE_LINUX_DEFAULT=\"$GRUB_PARAMS\"" /etc/default/grub 2>/dev/null; then
  sed -i "s#^GRUB_CMDLINE_LINUX_DEFAULT=.*#GRUB_CMDLINE_LINUX_DEFAULT=\"$GRUB_PARAMS\"#" /etc/default/grub
  if [ "$VBT_OK" -eq 1 ]; then
    update-initramfs -u -k all || warn "update-initramfs failed — check /boot manually"
  fi
  update-grub
  log "GRUB_CMDLINE_LINUX_DEFAULT updated, update-grub completed"
else
  log "GRUB already configured — skipping"
fi

#############################################################################
log "4/10 Tablet mode (second accelerometer + LTSM)"
#############################################################################
# Detailed explanation — there is no separate chuwi-tablet-mode directory
# anymore; everything is under configs/ + this block. See README.md, section
# on tablet-mode autodetection, and doc/DSDT-ACMG-excerpt.dsl.

MOD_VER="0.0.1"
MOD_SRC="/usr/src/chuwi-ltsm-hack-$MOD_VER"
# (no pipe to grep -q here on purpose: with `set -o pipefail`, grep -q closing
# its stdin early on first match sends SIGPIPE to dkms status, which then
# "fails" the whole pipeline even though grep matched — classic pitfall)
DKMS_STATUS="$(dkms status chuwi-ltsm-hack/$MOD_VER 2>/dev/null || true)"
if [[ "$DKMS_STATUS" != *installed* ]]; then
  rm -rf "$MOD_SRC"
  mkdir -p "$MOD_SRC"
  cp "$CONFIGS"/src/chuwi-ltsm-hack/* "$MOD_SRC"/
  dkms add "$MOD_SRC"
  dkms build chuwi-ltsm-hack/$MOD_VER
  dkms install chuwi-ltsm-hack/$MOD_VER
  log "chuwi-ltsm-hack built and installed via DKMS"
else
  log "chuwi-ltsm-hack already installed in DKMS — skipping build"
fi

install -m 644 -D "$CONFIGS/etc/modules-load.d/chuwi-ltsm-hack.conf" /etc/modules-load.d/chuwi-ltsm-hack.conf
install -m 644 -D "$CONFIGS/etc/modprobe.d/chuwi-ltsm-hack.conf" /etc/modprobe.d/chuwi-ltsm-hack.conf
install -m 644 -D "$CONFIGS/etc/udev/rules.d/70-sensor-chuwi-u300.rules" /etc/udev/rules.d/70-sensor-chuwi-u300.rules
install -m 644 -D "$CONFIGS/etc/udev/rules.d/70-chuwi-ltsm-hack.rules" /etc/udev/rules.d/70-chuwi-ltsm-hack.rules
udevadm control --reload

install -m 744 -D "$CONFIGS/usr/local/sbin/angle-sensor" /usr/local/sbin/angle-sensor
install -m 755 -D "$CONFIGS/usr/local/sbin/chuwi-tablet-control" /usr/local/sbin/chuwi-tablet-control
install -m 755 -D "$CONFIGS/usr/local/sbin/rotate-display" /usr/local/sbin/rotate-display
install -m 755 -D "$CONFIGS/usr/local/sbin/release-stuck-keys" /usr/local/sbin/release-stuck-keys
install -m 644 -D "$CONFIGS/etc/systemd/system/angle-sensor.service" /etc/systemd/system/angle-sensor.service
install -m 644 -D "$CONFIGS/etc/sysconfig/angle-sensor" /etc/sysconfig/angle-sensor
systemctl daemon-reload
# Re-run install.sh on an existing system: pick up the new unit/sysconfig
# without waiting for reboot (no-op if the static unit isn't active yet).
systemctl try-restart angle-sensor.service 2>/dev/null || true
# angle-sensor.service is a static unit (no [Install] section on purpose) —
# it's activated by udev via ENV{SYSTEMD_WANTS} in 70-sensor-chuwi-u300.rules
# when the accelerometers appear at boot, not by `systemctl enable`.

install -m 755 -D "$CONFIGS/usr/local/bin/chuwi-tablet-toggle" /usr/local/bin/chuwi-tablet-toggle
install -m 644 -D "$CONFIGS/usr/share/applications/chuwi-tablet-toggle.desktop" /usr/share/applications/chuwi-tablet-toggle.desktop
mkdir -p "$TARGET_HOME/Desktop"
cp "$CONFIGS/usr/share/applications/chuwi-tablet-toggle.desktop" "$TARGET_HOME/Desktop/"
chmod +x "$TARGET_HOME/Desktop/chuwi-tablet-toggle.desktop"
chown -R "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/Desktop"

log "Tablet mode installed (takes effect after reboot — the module and second accelerometer are created at boot)"

#############################################################################
log "5/10 Input and power management"
#############################################################################

# us/ru layout, CapsLock switches layout (see README.md — modeled after the
# personal NixOS config: xkb.layout="us,ru", xkb.options="grp:caps_switch").
install -m 644 -D "$CONFIGS/etc/default/keyboard" /etc/default/keyboard
setupcon --force 2>/dev/null || true

# Folding to 360° on this convertible physically passes through a position
# that the ACPI Lid Switch (SW_LID) and the physical power button (located
# right next to the hinge) treat as "close/power off" — out of the box logind
# reacts by suspending/powering off right in the middle of folding. Disable
# lid-switch reaction completely (our chuwi-ltsm-hack decides when to block
# input) and the short power-button press (keeping long press —
# HandlePowerKeyLongPress — for deliberate shutdown).
if ! grep -q '^HandleLidSwitch=ignore' /etc/systemd/logind.conf 2>/dev/null; then
  sed -i \
    -e 's/^#\?HandleLidSwitch=.*/HandleLidSwitch=ignore/' \
    -e 's/^#\?HandleLidSwitchExternalPower=.*/HandleLidSwitchExternalPower=ignore/' \
    -e 's/^#\?HandleLidSwitchDocked=.*/HandleLidSwitchDocked=ignore/' \
    -e 's/^#\?HandlePowerKey=.*/HandlePowerKey=ignore/' \
    -e 's/^#\?HandlePowerKeyLongPress=.*/HandlePowerKeyLongPress=poweroff/' \
    /etc/systemd/logind.conf
  log "logind: lid switch and short power press ignored, long-press power still powers off"
else
  log "logind already configured — skipping"
fi

# Touchpad: out of the box tap-to-click and natural scrolling are disabled.
# Applied via InputClass in xorg.conf.d instead of exec xinput in i3.conf —
# applied by Xorg itself at startup, independent of session exec order.
install -m 644 -D "$CONFIGS/etc/X11/xorg.conf.d/40-libinput-touchpad.conf" /etc/X11/xorg.conf.d/40-libinput-touchpad.conf

# PolicyKit agent — without it pkexec has no way to prompt for a password
# graphically (needed, for example, for Throne's Tun Mode — it does chown
# root:root + chmod u+s on its helper via pkexec on first enable). lxpolkit —
# the lightest available agent, without heavy DE dependencies.
apt-get install -y lxpolkit

# F-row (F1-F12): on this EC, keys without Fn send bare F-codes, while the
# desired function (volume/brightness/media) requires Fn — the opposite of
# what we want. This cannot be remapped in software at scancode level (see
# i3/config). For screen brightness: Fn+F6/F7 send ACPI
# video/brightness{down,up} events that nothing handles by default — we add
# our own handler. (F5 is KEYBOARD backlight, not screen brightness; the EC
# handles it entirely on its own with no trace in the OS and it cannot be
# intercepted in software — see TODO-BUGS.md.)
apt-get install -y acpid
usermod -aG video "$TARGET_USER"
# input group: needed by workspace-swipe (3-finger touchpad swipe -> i3
# workspace next/prev) and lid-lock-suspend (both read /dev/input/event*
# directly, via `libinput debug-events` / `evtest`, see step 6/10) —
# logind's per-session seat ACL does NOT propagate to processes i3 execs
# (confirmed: even i3-msg exec fails with Permission denied), only plain
# group membership on the device (root:input, 0660) does. Takes effect
# on next login.
usermod -aG input "$TARGET_USER"
install -m 755 -D "$CONFIGS/usr/local/sbin/brightness-step" /usr/local/sbin/brightness-step
install -m 644 -D "$CONFIGS/etc/udev/rules.d/90-backlight.rules" /etc/udev/rules.d/90-backlight.rules
install -m 644 -D "$CONFIGS/etc/acpi/events/brightnessdown" /etc/acpi/events/brightnessdown
install -m 644 -D "$CONFIGS/etc/acpi/events/brightnessup" /etc/acpi/events/brightnessup
udevadm control --reload
udevadm trigger --action=add --subsystem-match=backlight
systemctl restart acpid
log "screen brightness: brightness-step, acpid handler for Fn+F6/F7"

# Fan: EC firmware never stops the fan even at idle. minibookx-ctl (ishad0w)
# controls fan PWM along a temperature curve; install with --no-tablet
# because tablet mode is already handled by chuwi-ltsm-hack + angle-sensor
# (LTSM physically disables keyboard/touchpad).
if [ ! -x /usr/local/bin/minibookx-ctl ]; then
  CTL_TMP=$(mktemp -d)
  CTL_RELEASE=v0.2.0
  CTL_URL="https://github.com/ishad0w/minibookx-ctl/releases/download/$CTL_RELEASE"
  if wget -q -O "$CTL_TMP/SHA256SUMS" "$CTL_URL/SHA256SUMS" \
     && wget -q -O "$CTL_TMP/minibookx-ctl-x86_64-linux" "$CTL_URL/minibookx-ctl-x86_64-linux" \
     && (cd "$CTL_TMP" && grep ' minibookx-ctl-x86_64-linux$' SHA256SUMS > selected.sha \
         && sha256sum --check --status selected.sha); then
    chmod 700 "$CTL_TMP/minibookx-ctl-x86_64-linux"
    "$CTL_TMP/minibookx-ctl-x86_64-linux" --install
    mkdir -p /etc/systemd/system/minibookx-ctl.service.d
    cat > /etc/systemd/system/minibookx-ctl.service.d/no-tablet.conf <<'CTL_EOF'
[Service]
ExecStart=
ExecStart=/usr/local/bin/minibookx-ctl --daemon --config /etc/minibookx-ctl/config.conf --no-tablet
CTL_EOF
    systemctl daemon-reload
    systemctl enable --now minibookx-ctl.service
    log "minibookx-ctl installed (fan control; tablet mode left to our stack)"
  else
    warn "failed to download/verify minibookx-ctl — install manually if needed"
  fi
  rm -rf "$CTL_TMP"
else
  log "minibookx-ctl already installed — skipping"
fi

#############################################################################
log "6/10 i3 desktop (i3 + lightdm + lightdm-tiny-greeter + rofi + ...)"
#############################################################################

apt-get install -y --no-install-recommends \
  i3 i3status i3lock rofi polybar picom \
  lightdm lightdm-gtk-greeter \
  feh xss-lock scrot xclip alacritty firefox-esr \
  network-manager-gnome pulseaudio-utils playerctl libinput-tools luit \
  zsh dex \
  fonts-noto fonts-noto-cjk fonts-noto-color-emoji fonts-firacode fonts-dejavu \
  htop tmux \
  xserver-xorg xserver-xorg-video-intel xserver-xorg-input-libinput \
  x11-xserver-utils xinput

# lightdm-tiny-greeter — no Debian package, build from source
# (see configs/src/lightdm-tiny-greeter/README.md)
if [ ! -x /usr/bin/lightdm-tiny-greeter ]; then
  make -C "$CONFIGS/src/lightdm-tiny-greeter" clean all
  make -C "$CONFIGS/src/lightdm-tiny-greeter" install
  log "lightdm-tiny-greeter built and installed"
else
  log "lightdm-tiny-greeter already installed — skipping build"
fi

install -m 644 -D "$CONFIGS/etc/i3/config" /etc/i3/config
install -m 644 -D "$CONFIGS/etc/i3/i3status.conf" /etc/i3/i3status.conf
# i3status.conf above is kept only as a reference for which modules
# polybar mirrors — i3 config launches polybar instead of i3bar/i3status.
install -m 644 -D "$CONFIGS/home/.config/polybar/config.ini" "$TARGET_HOME/.config/polybar/config.ini"
install -m 755 -D "$CONFIGS/home/.config/polybar/battery.sh" "$TARGET_HOME/.config/polybar/battery.sh"
chown -R "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.config/polybar"
# picom: needed only for Handy overlay transparency (i3 has no compositor of
# its own; i3 config starts `picom -b`, config is read from
# ~/.config/picom.conf). xrender + no vsync — the working option on the DSI panel.
install -m 644 -D "$CONFIGS/home/.config/picom.conf" "$TARGET_HOME/.config/picom.conf"
chown "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.config/picom.conf"
install -m 644 -D "$CONFIGS/etc/i3/background.jpg" /etc/i3/background.jpg
# PNG copy for i3lock (-i only accepts PNG, unlike feh which reads jpg fine)
install -m 644 -D "$CONFIGS/etc/i3/background.png" /etc/i3/background.png
install -m 755 -D "$CONFIGS/usr/local/sbin/workspace-swipe" /usr/local/sbin/workspace-swipe
install -m 755 -D "$CONFIGS/usr/local/sbin/lid-lock-suspend" /usr/local/sbin/lid-lock-suspend
install -m 755 -D "$CONFIGS/usr/local/sbin/screen-lock" /usr/local/sbin/screen-lock

# light-locker (installed/autostarted by default) uses LightDM's greeter on
# VT8 for unlocking ("SwitchToGreeter") — on suspend/lid close this shows the
# login screen and switches VTs instead of showing i3lock on the session VT,
# and fights lid-lock-suspend/xss-lock. Hide it for the user; i3lock via
# screen-lock + xss-lock is the only locker.
install -d -o "$TARGET_USER" -g "$TARGET_USER" "$TARGET_HOME/.config/autostart"
install -m 644 -D "$CONFIGS/home/.config/autostart/light-locker.desktop" "$TARGET_HOME/.config/autostart/light-locker.desktop"
install -m 644 -D "$CONFIGS/home/.config/autostart/picom.desktop" "$TARGET_HOME/.config/autostart/picom.desktop"
chown "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.config/autostart/light-locker.desktop" "$TARGET_HOME/.config/autostart/picom.desktop"

# Firefox: enterprise policy instead of user.js — applied system-wide
# (regardless of profile), user cannot accidentally toggle it back via UI
# (all Preferences below are "locked"). Disables: all AI features
# (chat sidebar, page assist, link preview, smart tab groups, visual search
# — see README.md), telemetry, Normandy/Shield studies, crash reporting,
# Pocket, sponsored tiles/address-bar suggestions.
install -m 644 -D "$CONFIGS/etc/firefox-esr/policies.json" /usr/lib/firefox-esr/distribution/policies.json
# Debian moved the distribution dir from /usr/lib to /usr/share at some
# point during the firefox-esr 153 update — install to both so this
# keeps working whichever one this version of the package reads.
install -m 644 -D "$CONFIGS/etc/firefox-esr/policies.json" /usr/share/firefox-esr/distribution/policies.json

# userChrome.css — hides the native horizontal tab bar at the top
# (we use Sidebery, vertical tabs in the sidebar; two tab strips at once are
# not needed). toolkit.legacyUserProfileCustomizations.stylesheets should be
# enabled via policies.json above, but on firefox-esr 153 it didn't work for
# some reason (the "unlocked" default policy didn't apply, even though
# policies.json itself was read) — so we duplicate it with an explicit
# user.js. Profile(s) are created lazily by Firefox on first launch — if
# Firefox has never been launched at install time, there is nowhere to apply
# this and it simply gets skipped (re-run install.sh after the first Firefox
# launch if that happened on a clean install).
for profile_dir in "$TARGET_HOME"/.mozilla/firefox/*.default*; do
  [ -d "$profile_dir" ] || continue
  mkdir -p "$profile_dir/chrome"
  install -m 644 "$CONFIGS/firefox-chrome/userChrome.css" "$profile_dir/chrome/userChrome.css"
  grep -q legacyUserProfileCustomizations "$profile_dir/user.js" 2>/dev/null || \
    echo 'user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);' >> "$profile_dir/user.js"
  chown -R "$TARGET_USER:$TARGET_USER" "$profile_dir/chrome" "$profile_dir/user.js"
done

install -m 644 -D "$CONFIGS/etc/lightdm/lightdm.conf.d/50-default-session.conf" /etc/lightdm/lightdm.conf.d/50-default-session.conf
install -m 644 -D "$CONFIGS/etc/lightdm/lightdm.conf.d/60-rotate.conf" /etc/lightdm/lightdm.conf.d/60-rotate.conf
install -m 644 -D "$CONFIGS/etc/lightdm/lightdm.conf.d/70-greeter.conf" /etc/lightdm/lightdm.conf.d/70-greeter.conf
install -m 755 -D "$CONFIGS/usr/local/bin/lightdm-rotate.sh" /usr/local/bin/lightdm-rotate.sh

systemctl enable lightdm
systemctl set-default graphical.target

log "i3 desktop installed. Screen rotation and touchscreen calibration are already set in /etc/i3/config (exec xrandr / xinput)."

#############################################################################
log "7/10 Throne (AmneziaWG + V2Ray/Xray), Telegram Desktop and Handy"
#############################################################################

# Throne — continuation of NekoRay/NekoBox after EOL, the only Linux client
# found with a normal .deb and GUI that supports both AmneziaWG and
# Xray/V2Ray (vless/vmess/ss/trojan) in one app, with a tray icon in i3bar
# (see tray_output primary in /etc/i3/config).
if ! dpkg -l throne 2>/dev/null | grep -q '^ii'; then
  THRONE_DEB="$(mktemp --suffix=.deb)"
  THRONE_URL="$(python3 -c "
import json, urllib.request
data = json.load(urllib.request.urlopen('https://api.github.com/repos/throneproj/Throne/releases/latest'))
for a in data['assets']:
    if a['name'].endswith('-debian-amd64.deb') and 'system-qt' not in a['name']:
        print(a['browser_download_url']); break
")"
  [ -n "$THRONE_URL" ] || die "could not find .deb in the latest throneproj/Throne release — asset name may have changed"
  wget -q -O "$THRONE_DEB" "$THRONE_URL"
  apt-get install -y "$THRONE_DEB"
  rm -f "$THRONE_DEB"
  log "Throne installed ($THRONE_URL) — no profiles yet, add them via Program → import from link"
else
  log "Throne already installed — skipping"
fi

# Throne's Tun Mode runs chown root:root + chmod u+s on its helper
# (ThroneCore) via pkexec ITSELF on first enable in the UI — but it breaks
# (QProcess::system("pkexec ...") fails with code 32512 =
# 127<<8 = "command not found" even when pkexec/chown are definitely in
# PATH; looks like a Throne bug, not the environment — not investigated
# to the end). Easier to install root+setuid here right away, then
# ThroneCore elevates itself on startup and Throne doesn't need pkexec at all.
if [ -f /opt/Throne/ThroneCore ] && [ ! -u /opt/Throne/ThroneCore ]; then
  chown root:root /opt/Throne/ThroneCore
  chmod u+s /opt/Throne/ThroneCore
  log "ThroneCore: root:root + setuid — Tun Mode will not ask for a password"
fi

# Telegram Desktop (official client) — Debian trixie repositories have no
# package. Previously installed as a Flathub Flatpak, but the flatpak
# sandbox added noticeable startup delay (bwrap + dbus portal) — often >15s
# before the window appeared, while native Alacritty/Firefox start
# instantly. Instead, download the official static binary straight from
# telegram.org (same upstream telegramdesktop/tdesktop) — no sandbox,
# starts immediately.
if [ ! -x /opt/Telegram/Telegram ]; then
  TG_TARBALL="$(mktemp --suffix=.tar.xz)"
  curl -fsSL -o "$TG_TARBALL" "https://telegram.org/dl/desktop/linux"
  mkdir -p /opt/Telegram
  tar -xJf "$TG_TARBALL" -C /opt/Telegram --strip-components=1
  rm -f "$TG_TARBALL"
  log "Telegram Desktop unpacked to /opt/Telegram"
else
  log "/opt/Telegram/Telegram already exists — skipping download (update manually)"
fi
install -m 644 -D "$CONFIGS/usr/share/applications/Telegram.desktop" /usr/share/applications/Telegram.desktop

# Handy (https://github.com/cjpais/Handy) — voice input/dictation with the
# Recording overlay. On X11 gtk-layer-shell is unavailable, so in i3 config
# the Recording window is floating with no border, and picom is needed for
# transparency (see the i3 desktop step). Handy's own settings live in
# ~/.local/share/com.pais.handy (not stored in the repo).
if ! dpkg -l handy 2>/dev/null | grep -q '^ii'; then
  HANDY_DEB="$(mktemp --suffix=.deb)"
  HANDY_URL="$(python3 -c "
import json, urllib.request
data = json.load(urllib.request.urlopen('https://api.github.com/repos/cjpais/Handy/releases/latest'))
for a in data['assets']:
    if a['name'].endswith('_amd64.deb'):
        print(a['browser_download_url']); break
")"
  [ -n "$HANDY_URL" ] || die "could not find amd64 .deb in the latest cjpais/Handy release — asset name may have changed"
  wget -q -O "$HANDY_DEB" "$HANDY_URL"
  apt-get install -y "$HANDY_DEB"
  rm -f "$HANDY_DEB"
  log "Handy installed ($HANDY_URL)"
else
  log "Handy already installed — skipping"
fi

#############################################################################
log "8/10 zsh + oh-my-zsh (modeled after the NixOS config)"
#############################################################################
# Based on https://github.com/TrueBad0ur/nixosconfig
# thinkpadx200s_config/configuration.nix (ohMyZsh.plugins=[git sudo],
# autosuggestions.enable, syntaxHighlighting.enable, shellAliases {...}),
# but the theme is powerlevel10k (what the user actually uses; the committed
# config says "dieter", which diverged from the real state — the discrepancy
# wasn't investigated, just install what's needed). Port what isn't tied to
# NixOS/ThinkPad — no nixos-rebuild/generations aliases and no multi-monitor
# "display" alias (that was for a specific ThinkPad + external monitor).
# neofetch is archived upstream and absent from Debian trixie — use the
# already-installed fastfetch.

apt-get install -y --no-install-recommends zsh fastfetch

# powerlevel10k needs a Nerd Font for its icons/glyphs to render — Debian
# has no nerd-font package at all, so grab the exact 4 TTFs p10k's own
# docs recommend (MesloLGS NF) straight from its repo.
FONT_DIR="/usr/share/fonts/truetype/meslolgs-nf"
if [ ! -d "$FONT_DIR" ]; then
  mkdir -p "$FONT_DIR"
  for variant in Regular Bold Italic "Bold%20Italic"; do
    name="${variant//%20/ }"
    wget -q -O "$FONT_DIR/MesloLGS NF $name.ttf" \
      "https://github.com/romkatv/powerlevel10k-media/raw/master/MesloLGS%20NF%20$variant.ttf"
  done
  fc-cache -f "$FONT_DIR" >/dev/null
  log "MesloLGS NF (powerlevel10k font) installed"
else
  log "MesloLGS NF already installed — skipping"
fi

OMZ_DIR="$TARGET_HOME/.oh-my-zsh"
if [ ! -d "$OMZ_DIR" ]; then
  su - "$TARGET_USER" -c "RUNZSH=no CHSH=no KEEP_ZSHRC=yes sh -c \"\$(wget -qO- https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)\""
  log "oh-my-zsh installed"
else
  log "oh-my-zsh already installed — skipping"
fi

ZSH_CUSTOM="$OMZ_DIR/custom"
for plugin in zsh-autosuggestions zsh-syntax-highlighting; do
  if [ ! -d "$ZSH_CUSTOM/plugins/$plugin" ]; then
    su - "$TARGET_USER" -c "git clone --depth=1 https://github.com/zsh-users/$plugin \"$ZSH_CUSTOM/plugins/$plugin\""
  fi
done
if [ ! -d "$ZSH_CUSTOM/themes/powerlevel10k" ]; then
  su - "$TARGET_USER" -c "git clone --depth=1 https://github.com/romkatv/powerlevel10k \"$ZSH_CUSTOM/themes/powerlevel10k\""
fi

cat > "$TARGET_HOME/.zshrc" << 'ZSHRC_EOF'
export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="powerlevel10k/powerlevel10k"
plugins=(git sudo zsh-autosuggestions zsh-syntax-highlighting)
source $ZSH/oh-my-zsh.sh
[[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh

alias emacs="emacs -nw"
alias ls="ls --color"
alias k="kubectl"

[[ $commands[kubectl] ]] && source <(kubectl completion zsh)
[[ $commands[fastfetch] ]] && fastfetch

proxyon() {
	export http_proxy="http://localhost:2080"
	export https_proxy="http://localhost:2080"
	export HTTP_PROXY="http://localhost:2080"
	export HTTPS_PROXY="http://localhost:2080"
	echo "proxy on: localhost:2080"
}

proxyoff() {
	unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
	echo "proxy off"
}

# SHIFT-JIS BBS (e.g. ktbbs.hanzou.jp) — terminal is UTF-8, server is
# Shift-JIS, luit converts both ways. `-encoding SJIS` (without an
# underscore!) is the name from luit's internal table, not a file on disk
# and not a glibc locale; `-encoding SHIFT_JIS`/`LANG=ja_JP.SJIS` etc. don't
# work even though they are formally the same codec (strace confirmed: the
# needed gconv module SJIS.so is opened either way, luit just doesn't
# recognize the other name). No extra locale/locale-gen is required.
alias sjssh='luit -encoding SJIS ssh'
ZSHRC_EOF
chown "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.zshrc"

chsh -s "$(command -v zsh)" "$TARGET_USER"

# Alacritty doesn't know about MesloLGS NF by default — without this,
# powerlevel10k icons/glyphs won't render in the terminal (tofu boxes).
install -m 644 -D "$CONFIGS/home/.config/alacritty/alacritty.toml" "$TARGET_HOME/.config/alacritty/alacritty.toml"
chown -R "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.config/alacritty"

log "zsh is now the default shell for $TARGET_USER (powerlevel10k theme, git/sudo/autosuggestions/syntax-highlighting plugins)"

#############################################################################
log "9/10 Known bugs / TODOs"
#############################################################################
warn "There are open bugs — see TODO-BUGS.md in the repository root."

#############################################################################
log "10/10 Done"
#############################################################################

apt-get autoremove -y --purge
apt-get clean

echo
echo "Installation complete. A reboot is required so that:"
echo "  - GRUB parameters take effect (display)"
echo "  - the chuwi-ltsm-hack module loads and the second accelerometer is created"
echo "  - lightdm/i3 starts instead of the current session"
echo

if [ "$SKIP_REBOOT" -eq 1 ]; then
  echo "Reboot skipped (--skip-reboot). Run 'reboot' manually."
elif confirm "Reboot now?"; then
  reboot
else
  echo "Don't forget to reboot later."
fi
