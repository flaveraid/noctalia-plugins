# Architecture

## Entries and data flow

```
 rfkill event ─┐                       ┌─> model ──> widget.luau (glyph, tooltip)
 nmcli monitor ┤                       │          └─> panel.luau (when open)
 onResume ─────┼─> service.luau ───────┤
 cmd.widget ───┤   (owns everything)   └─> rfkill / nmcli / bluetoothctl, state.json
 cmd.panel ────┘
 onIpc ────────┘
```

The three entries are isolated Luau VMs. They share data only through `noctalia.state`. Values
are copied, so they must be plain tables.

| Key | Writer | Content |
| --- | --- | --- |
| `model` | service | `{ airplane, ready, affected = {item…}, left = {item…}, sync }` |
| `cmd.widget` | widget | `{ action = "toggle", n, t }` |
| `cmd.panel` | panel | `set {value}`, `radio {type, blocked}`, `move {type, section}`, `refresh`, plus `n, t` |

Each `item` is `{ type, blocked, hard, names?, restoreOn? }`:

- `names` is set only while the radio is on.
- `restoreOn` is set only while airplane mode is on and the radio has a restore record.

`sync` changes only to force a republish (see "Snapping back").

## Reading radio state

`readRfkill()` lists `/sys/class/rfkill/rfkill*` and reads `type`, `soft` and `hard`. Devices of
the same type are merged:

- A type is *blocked* only if all its devices are soft-blocked.
- A type is *hard* only if all its devices are hard-blocked.

A ThinkPad, for example, exposes both `tpacpi_bluetooth_sw` and `hci0` as bluetooth. Sysfs reads
are synchronous because the attributes are tiny.

Modems that rfkill doesn't expose (many MBIM/QMI modems) are shown as `wwan` from NetworkManager's
`WWAN` switch. `refresh()` reads that switch, and only when `nmcli device` lists a gsm/cdma device
and rfkill has no wwan.

`commit()` re-reads sysfs, places newly seen types into a section (`DEFAULT_IGNORED` → left,
everything else → affected, `CELLULAR` forced to affected) and publishes. It returns whether
anything changed. `publish()` drops a model identical to the last one it sent.

## Events (no polling)

| Source | Action |
| --- | --- |
| `rfkill event` stream (one line per change, plus one per device at start) | `commit()`; if something changed, `settle()` and `refresh()` |
| `nmcli monitor` stream (bursts of lines per change) | `refresh()` |
| panel opens (`refresh` command) | `commit()`, `refresh()` |
| `onResume` | `commit()`, `refresh()` |

Both streams run inside a small shell retry loop (5 tries, 5 s apart) under `stdbuf -oL`.
Noctalia kills them on reload or unload.

`refresh()` runs `nmcli -t -f TYPE,STATE,CONNECTION device` and `bluetoothctl devices Connected`
in parallel, each under `timeout 5`. A call made while a refresh is running sets `refreshAgain`,
so a burst of N events costs at most two lookups. Callers that need fresh data
(`applyBlocks` after `nmcli radio wwan`) pass a callback, which runs after a lookup that
*started after* the call.

## Command pipeline

```
watcher ──> queue (max 8) ──> settle() ──> enforce() ──> applyBlocks()
                                   └──────> runCommand() ─┘        │
                                   ^                               │
                                   └──── afterCommand(needsSync) <─┘
```

- `settle()` returns immediately while `busy`. Otherwise it re-reads the radios, runs `enforce()`,
  and if that started nothing, runs the next queued command.
- `applyBlocks(wanted, done)` batches the work into at most one `rfkill block a b…`, one
  `rfkill unblock c…` and one `nmcli radio wwan on|off`, all argv form. It sets `busy` until
  every process exits (and, for nmcli, until the modem switch has been re-read). It notifies on
  any failure.
- Serializing matters. Each command's recorded state must come from the radios as the previous
  command left them. Without it, quick on → off → on toggles could record "was blocked" and
  leave radios off for good.
- `refresh` commands skip the queue because they don't change radios.

### Stale commands

`noctalia.state` survives a service restart, so the service could see the last command again.
At startup it remembers the current `cmd.widget` / `cmd.panel` values. It ignores one delivery
that matches by `n` and `t`. It does not compare timestamps with the start time, because `nowMs`
is a wall clock.

### Snapping back

The panel's switches flip as soon as they are clicked. If the command is refused or fails, the
radio state doesn't change, `publish()` would skip the identical model, and the switch would stay
wrong. Such commands end with `done(true)`, which bumps `sync` so the next publish goes out and
the panel re-renders.

## Airplane mode lifecycle

Persisted in `state.json`: `{ version = 2, airplane, affected, left, saved, allowed }`.

**Turn on:** `saved = {}`, `allowed = {}`. For each present affected radio, record
`saved[t] = currently blocked`, then block it.

**During the flight:**

| Event | Result |
| --- | --- |
| User switches an affected radio on in the panel | `saved[t] = false`, `allowed[t] = true`, unblock (cellular: refused) |
| User switches an affected radio off in the panel | `saved[t] = true`, `allowed[t] = nil`, block |
| User switches an ignored radio | Applied, with no record |
| Radio moved into affected | `saved[t] = current`, block now |
| Radio moved out of affected | Record dropped, radio left as it is |
| Something else unblocks an affected radio that isn't allowed (reboot, resume, airplane key, other app) | `enforce()` re-blocks it, at most `MAX_REBLOCKS` (3) times per flight, then notifies and stops for that radio |
| A new affected radio appears (e.g. USB dongle) | Recorded as `saved[t] = false` (it was on) and blocked |

**Turn off:** apply `saved` (block the ones that were off, unblock the ones that were on), then
clear `saved` and `allowed`. A legacy `state.json` (no `version`) with airplane mode on and no
records unblocks every affected radio instead.

Re-block counters are kept in memory only. A restart during a flight resets them.

## IPC

`onIpc(event)` accepts `toggle`, `on` and `off` and queues them like widget commands:

```
noctalia msg plugin flaveraid/airplane-mode:service all toggle
```

## Known limits

- The service can't tell the airplane key apart from any other tool that unblocks a radio (see
  `airplane-key.md`).
- If `rfkill event` fails 5 times, outside changes aren't seen until the plugin reloads (logged).
- Bluetooth connection names update only on radio changes, panel open and NetworkManager events.
  BlueZ has no cheap event stream that is used here.
