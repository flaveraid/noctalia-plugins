# Airplane Mode (Noctalia plugin)

![Airplane Mode panel](thumbnail.webp)

One switch to turn off Wi-Fi, mobile broadband and any other radios you choose for air travel,
and put each radio back the way it was when you land.

## Use

- **Bar button:** left click opens the panel. Right click turns airplane mode on or off. Hover
  for each radio's state, and the state it will return to.
- **Panel:**
  - The main switch turns airplane mode on or off.
  - Each radio row has its own switch.
  - The arrow moves a radio between the two lists:
    - **Soft Block List:** turned off while airplane mode is on, then put back.
    - **Ignore List:** airplane mode leaves these alone.
  - By default everything is on the Soft Block List except Bluetooth, which is allowed on most
    flights.
  - Mobile broadband (wwan) always stays on the Soft Block List and can't be turned on during a
    flight.
- **Command line / key binding:**
  `noctalia msg plugin flaveraid/airplane-mode:service all toggle` (also `on` / `off`).

## How it behaves

- **Turning on** records which radios were on and turns the Soft Block List off.
- **Turning off** puts each of those radios back exactly as it was.
- **Changes during the flight win.** If you turn Wi-Fi on from the panel mid-flight, for in-flight
  Wi-Fi, it stays on afterwards and airplane mode won't fight you. Moving a radio onto the Soft
  Block List turns it off right away. Moving one off it leaves it as it is.
- **Airplane mode stays on until you turn it off,** across reboots and suspend. If something else
  turns a blocked radio back on, such as a reboot, the laptop's airplane key, or another app, the
  plugin turns it off again. If something keeps turning a radio back on (more than 3 times in one
  flight), the plugin stops and shows a notification.
- **Hardware switches:** a radio that is hardware-blocked is marked "(hardware blocked)", and its
  switch is disabled.

See [docs/airplane-key.md](docs/airplane-key.md) for how a laptop's airplane key fits in.

## Requirements

- `rfkill` (util-linux). Required. Your user needs write access to `/dev/rfkill`, which
  elogind/systemd-logind grants to the active session.
- `nmcli` (NetworkManager). Optional: shows connected network names, and controls modems that
  have no rfkill switch.
- `bluetoothctl` (BlueZ). Optional: shows connected Bluetooth device names.
- `stdbuf`, `timeout` (coreutils). Optional, used when present.
- Noctalia with plugin API 48 or newer.

## Files

State is kept in the plugin data directory (`noctalia.pluginDataDir()`) as `state.json`.

## Development

See [AGENTS.md](AGENTS.md), [docs/architecture.md](docs/architecture.md) and
[docs/testing.md](docs/testing.md).
