# The laptop airplane key

Observed on a ThinkPad T14s Gen 2i (kernel 7.3, `CONFIG_RFKILL_INPUT=y`, Noctalia 5.7) on
2026-12-11. The key was pressed twice while `rfkill event` was recording.

## What the key does

```
idx 3 type 1 (wlan) op 2 soft 1 hard 0   <- first press: Wi-Fi soft-blocked
idx 3 type 1 (wlan) op 2 soft 0 hard 0   <- second press: Wi-Fi unblocked
```

- Only **Wi-Fi** (`phy0`) changes. Bluetooth (`tpacpi_bluetooth_sw`, `hci0`) and mobile broadband
  (`tpacpi_wwan_sw`) are untouched. The key is *not* a full airplane mode on this machine.
- It is a **soft** block, the same kind `rfkill block wlan` sets, not a hardware block.
- The key's keysym is **`XF86WLAN`** (kernel `KEY_WLAN`), not `XF86RFKill` (`KEY_RFKILL`).
  The kernel's rfkill input handler (`rfkill-input`) turns `KEY_WLAN` into a toggle of every
  wlan device, which explains why only Wi-Fi changes and no user-space program logs anything. A
  `KEY_RFKILL` would have toggled every radio type.

## Does Noctalia understand it?

Noctalia sees the **result**, not the key. Wi-Fi turning off reaches it through NetworkManager
and rfkill, and the log shows a popup surface about 100 ms after each change. Nothing in the
shell binds or logs the key itself.

This plugin sees the change through its `rfkill event` stream:

- **Airplane mode off:** the key just toggles Wi-Fi. The plugin shows the new state and does
  nothing else.
- **Airplane mode on, Wi-Fi on the Soft Block List:** pressing the key turns Wi-Fi back on, and
  the plugin re-blocks it (up to 3 times per flight). To use in-flight Wi-Fi, turn Wi-Fi on from
  the panel instead. That marks it as allowed.
- **Wi-Fi on the Ignore List:** the key and the plugin never interact.

## Making the key toggle the whole airplane mode (optional)

The kernel handles the key before the compositor sees it, so binding it in labwc alone would
toggle Wi-Fi *and* send the binding. A clean setup needs two parts:

1. Stop the kernel handling. A program that holds `/dev/rfkill` open with the
   `RFKILL_IOCTL_NOINPUT` ioctl does this; GNOME's rfkill daemon does it. Nothing on this system
   does it today.
2. Bind `XF86WLAN` in labwc to
   `noctalia msg plugin flaveraid/airplane-mode:service all toggle`.

This is not implemented. Without step 1, the plugin's re-blocking keeps airplane mode correct
anyway.
