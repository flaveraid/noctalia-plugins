# Manual test plan

Run against a live shell with the plugin installed (symlinked into
`~/.local/share/noctalia/plugins/`). Keep two terminals open:

```
rfkill event
tail -f ~/.cache/noctalia/noctalia.log | grep script-runtime
```

Before starting, record `rfkill` output so you can restore your radios afterwards.

## Basics

1. Reload the plugin. The log shows `plugin loaded: airplane=… affected=[…] ignored=[…]`.
2. Open the panel. Every rfkill type appears in one section; Bluetooth starts in the Ignore List.
3. Hover the bar button. The tooltip lists airplane mode and every radio.

## Turning on and off

4. With Wi-Fi on and mobile broadband off, turn airplane mode on. Both are blocked. The tooltip
   shows `Wi-Fi Off → On` and `Mobile Broadband Off → Off`.
5. Turn it off. Wi-Fi comes back and mobile broadband stays off.
6. Right-click the widget 3 times quickly. You end with airplane mode on, and no radio is left
   wrongly recorded as "was off" (turn it off again and check).

## In-flight edits

7. Airplane on. Switch Wi-Fi on in the panel. It stays on (no re-block in the log). Turn airplane
   mode off: Wi-Fi stays on.
8. Airplane on. Move Bluetooth to the Soft Block List. It turns off right away. Turn airplane
   mode off: Bluetooth comes back.
9. Airplane on. The mobile broadband switch is disabled, and its arrow shows a lock.

## Enforcement

10. Airplane on, Wi-Fi not allowed. Run `rfkill unblock wlan`. The plugin re-blocks it and logs
    `re-blocking radios…`.
11. Repeat step 10 four times. After the third re-block a notification says Wi-Fi keeps turning
    back on, and the plugin stops re-blocking it.
12. Airplane on. Press the laptop airplane key (see `airplane-key.md`). Wi-Fi is re-blocked.
13. Airplane on. Suspend and resume, and reboot. Affected radios stay off.

## Failure handling

14. Temporarily make `rfkill` fail, e.g. run it without `/dev/rfkill` access. A notification
    shows the failed command, and the panel switch snaps back to the real state.
15. Stop bluetoothd. Opening the panel still finishes ("Reading radios…" goes away within about
    5 s).

## Afterwards

Turn airplane mode off and restore any radios you changed by hand.
