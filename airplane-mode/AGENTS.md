# AGENTS.md

Instructions for coding agents working on the Airplane Mode Noctalia plugin
(`flaveraid/airplane-mode`). Read `docs/architecture.md` before changing behavior.

## What this is

A Noctalia shell plugin (Luau) that turns travel-relevant radios off with one switch and puts
each one back afterwards. It uses `rfkill` and, when available, `nmcli` and `bluetoothctl`.
API reference: https://docs.noctalia.dev/noctalia/plugins/development/ (runtime API, entries,
declarative UI, manifest).

## Layout

| File | Role |
| --- | --- |
| `plugin.toml` | Manifest: id, `plugin_api` (48, for `onResume`), entries. |
| `service.luau` | The only code that reads radio state, runs commands, persists state and enforces airplane mode. |
| `widget.luau` | Bar button. Left click toggles the panel, right click toggles airplane mode. Renders the model only. |
| `panel.luau` | Panel UI. Renders the model and sends commands. Holds no radio state of its own. |
| `radios.luau` | Shared helpers: radio labels, icons, On/Off text, the English log summary. |
| `translations/en.json` | All user-visible text. Log text is English and not translated. |
| `docs/` | Architecture, airplane-key notes, manual test plan. |

The installed copy is usually a symlink at `~/.local/share/noctalia/plugins/airplane-mode`.
`.luau` edits hot-reload; manifest changes apply on the next config reload.

## Invariants (do not break)

1. **One owner.** Only `service.luau` touches radios, sysfs, subprocesses or `state.json`. The
   widget and panel communicate only through `noctalia.state`: they read `model` and write
   `cmd.widget` / `cmd.panel`.
2. **One blocking operation at a time.** Commands that change radios or sections go through
   `queue` → `settle()` → `runCommand()`. `busy` is true from the first `rfkill`/`nmcli` until
   the radios have been re-read. Never call `applyBlocks` from anywhere but a command handler
   or `enforce()`, and never while `busy`.
3. **`cfg.airplane` is the user's intent.** While it is on, `enforce()` re-blocks affected radios
   that come back on, unless they are in `cfg.allowed`. It re-blocks a radio at most
   `MAX_REBLOCKS` times per flight, then notifies.
4. **Restore records.** `cfg.saved[type]` is the soft-blocked state to restore when airplane mode
   turns off. Turning airplane mode on writes it. In-flight edits from the panel overwrite it, so
   the user's last choice wins.
5. **Cellular (`CELLULAR`, currently `wwan`) is always affected** and can't be turned on while
   airplane mode is on. `panel.luau` mirrors the table to disable controls. Keep both in sync.
6. **Every command is a distinct value.** Senders set an incrementing `n` and `t = nowMs()`. The
   service ignores only the exact command that was left in state from before it started. Don't
   filter by time: `nowMs` is a wall clock.
7. **Snap back on no-op or failure.** A command that is refused, does nothing or fails ends with
   `done(true)`. That bumps `model.sync` so a panel control the user flipped re-renders to the
   real state.
8. **No polling.** Changes arrive from `rfkill event` and `nmcli monitor` streams, the panel's
   `refresh` command and `onResume`. `refresh()` merges overlapping calls into at most one rerun.
   There is no timer API in services (only `setUpdateInterval`), so don't add periodic work.
9. **Lookups time out.** Run nmcli/bluetoothctl through `lookup()` (`timeout 5`). bluetoothctl
   hangs forever without bluetoothd, and a callback that never arrives leaves `refreshing` stuck.
10. **argv form for `runAsync`.** Never build shell strings from radio names or connection names.
    `runStream` only takes a shell string, so keep its commands constant.

## Conventions

- Luau with `--!nonstrict`, two-space indent, `local function`. Comments explain *why*.
- Command and setting text goes in `translations/en.json` (nested keys, read with `noctalia.tr`).
  Use plain words ("turned off", "mobile broadband") rather than rfkill jargon in UI text.
- UI colors: palette roles only. `surface_variant` is deprecated; use `surface_container`.
- Give repeated UI nodes a `key` so toggles survive re-renders.
- `ui.toggle` `onChange` receives the **string** `"true"` or `"false"`.
- Bump `version` in `plugin.toml` for user-visible changes. Raise `plugin_api` only when you use
  a newer API, and note which one.

## Checking your work

- `noctalia plugins lint <path-to-plugin-dir>` validates the manifest only. There is no Luau
  type checker in this environment, so read changed code paths end to end.
- Follow `docs/testing.md` against a running shell. Watch `~/.cache/noctalia/noctalia.log`
  (lines tagged `[script-runtime]`) and `rfkill event` in a terminal.
- Never leave the user's radios changed after testing. Note their state with `rfkill` before you
  start, and restore it afterwards.
