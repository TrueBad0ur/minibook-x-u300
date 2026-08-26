# Known bugs / TODO

These are the open issues that still need debugging or verification.

1. **F5 (without Fn) does not toggle keyboard backlight.** Fn+F5 works
   (the EC toggles the backlight itself). Investigated thoroughly,
   found nothing — see below. F2-F4, F6-F9 without Fn work (see
   `configs/etc/i3/config`, step 5/10 in `install.sh`). Decided to leave
   it as is for now (Fn+F5 remains the only way).

   What was tried (2026-08-26):
   - `evtest` + `acpi_listen` on bare/Fn+F5 — no evdev event and no ACPI
     notify is generated at all.
   - Existing project for this hardware —
     https://github.com/fstanis/chuwi-minibook (`minibook_ec` DKMS module,
     IT5570E EC). Built and loaded it (`dmesg`: "kbd_bl registered", no
     errors) — but `/sys/class/leds/minibook::kbd_backlight/brightness`
     produces no visible effect. The author tested on MiniBook X
     N100/N150 (Alder Lake-N), while ours is Raptor Lake-U — a different
     board/firmware revision (`ec_version` = `1.1 kb=0 tp=6`).
   - Patched the module with a debug interface (`i2ec_addr`/`i2ec_value`,
     raw I2EC read/write) and dumped ranges `0x1600-0x1900` +
     `0x0380-0x0420` before/after a physical Fn+F5. Found `0x1656` — bit
     `0x80` toggles cleanly in sync with Fn+F5 (confirmed twice). But it
     turned out to be a **reflection** of state, not control: writing to
     `0x1656` manually has no effect — light doesn't change.
   - Called `_Q60`/`_Q61` (EC Query methods, similar to the `LTSM`
     pattern `SPC0(0x090E000C, ...)`) via `acpi_call` — no effect either.
   - Checked the separate HID device `Intel HID events`
     (`/dev/input/event6`, `INTC1078:00` — supports `KEY_UNKNOWN`, through
     which many Q-methods send `HPEM()` events) — caught nothing in two
     attempts.

   Conclusion: appears to be logic fully inside the EC firmware with no
   visible hook from the OS through the tried paths. Next step — either
   disassemble the IT5570E firmware itself, or write to the author of
   `fstanis/chuwi-minibook` (they clearly have tooling for this exact
   EC — might be interested in extending it to our board revision). All
   temporary modules/patches (acpi_call, patched minibook_ec) were
   removed from the machine after investigation — not added to the
   repository.

2. **`ACCEL_MOUNT_MATRIX` for the base accelerometer** in
   `configs/etc/udev/rules.d/70-sensor-chuwi-u300.rules` is identity
   (`1,0,0;0,1,0;0,0,1`). It empirically gives working LAPTOP/TABLET
   detection, but was never checked for correctness in an absolute
   sense — it just happened to work. It is also used for the physical
   opening angle `theta` (`TABLET_ANGLE=200`, `TABLET_EXIT_ANGLE=185`)
   and automatic screen rotation (`rotate-display`); if precise angle
   calibration is needed, it may require recalculation.

3. **`left_side_up` vs `right_side_up` in `video=DSI-1:panel_orientation=`
   (GRUB parameter) — the discrepancy was never fully explained.**
   Neither affected KWin/Wayland (tested earlier, before switching to
   i3/X11). Now orientation is fully controlled via `xrandr` in
   `/etc/i3/config`, so the kernel parameter has virtually no effect
   (except the very earliest stage before Xorg starts). `install.sh`
   sets `right_side_up` for consistency, but that was not verified
   separately.

4. **`release-stuck-keys` was tested only on a few single stuck keys**
   (one key at a time). Behavior with TWO+ simultaneously held keys at
   the moment of switching (for example, a held modifier + letter) has
   not been tested — theoretically it should release all stuck codes at
   once (the implementation reads the full `EVIOCGKEY` bitmap, not a
   single code), but there was no live test with a key combination.
