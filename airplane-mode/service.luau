--!nonstrict
-- Airplane Mode service. Owns all radio state and runs every rfkill/nmcli/bluetoothctl call.
-- The widget and panel send commands through noctalia.state ("cmd.widget" / "cmd.panel") and
-- render the "model" this service publishes. See docs/architecture.md for the full design.
--
-- Radio state is read from /sys/class/rfkill whenever the long-lived `rfkill event` stream
-- reports a change. Connection names and NetworkManager's modem switch come from nmcli, and
-- Bluetooth device names from bluetoothctl; that lookup ("refresh") runs at startup, on resume,
-- when the panel opens, when a radio's state changes, and when `nmcli monitor` reports a change.

local radioInfo = require("./radios.luau")

-- Radios that start in the "left" (ignored) section instead of "affected".
local DEFAULT_IGNORED = { bluetooth = true }
-- Radios that always stay in "affected" and can't be turned on while airplane mode is on.
-- panel.luau mirrors this table.
local CELLULAR = { wwan = true }

local SYSFS = "/sys/class/rfkill"
-- sysfs type names that differ from the names used by the UI and `rfkill block`.
local TYPE_ALIASES = { ultrawideband = "uwb" }

-- NetworkManager device types, mapped to rfkill type names.
local NM_TYPES = { wifi = "wlan", gsm = "wwan", cdma = "wwan" }

-- Commands that change radios or sections run one at a time, in order. Extra commands beyond
-- this many are dropped (e.g. someone holding down a mouse button on the widget).
local MAX_QUEUE = 8
-- While airplane mode is on, a radio that something else keeps turning back on is re-blocked at
-- most this many times per flight before the service gives up and notifies.
local MAX_REBLOCKS = 3
-- Seconds before a lookup command (nmcli/bluetoothctl) is killed. bluetoothctl waits forever
-- when bluetoothd isn't running.
local LOOKUP_TIMEOUT = "5"

-- stdbuf keeps a stream command from block-buffering its output when writing to a pipe. If a
-- stream exits, retry a few times, then stop (live updates are lost until the plugin reloads).
local STDBUF = noctalia.commandExists("stdbuf") and "stdbuf -oL " or ""
local function retrying(cmd)
  return "for i in 1 2 3 4 5; do " .. STDBUF .. cmd .. "; sleep 5; done"
end

local HAS_NMCLI = noctalia.commandExists("nmcli")
local HAS_BTCTL = noctalia.commandExists("bluetoothctl")
local HAS_TIMEOUT = noctalia.commandExists("timeout")

local dataDir = noctalia.pluginDataDir()
local DATA = dataDir and (dataDir .. "/state.json") or nil

-- Persisted (state.json).
--   airplane  whether airplane mode is on (the user's intent; enforced against the radios)
--   affected  ordered radio types that airplane mode blocks ("Soft Block List")
--   left      ordered radio types airplane mode never touches ("Ignore List")
--   saved     type -> soft-blocked state to restore when airplane mode turns off
--   allowed   type -> true for affected radios the user turned on from the panel mid-flight
local cfg = { version = 2, airplane = false, affected = {}, left = {}, saved = {}, allowed = {} }
-- An older state.json with airplane mode on and no records: unblock every affected radio on off.
local legacyRestore = false

-- Current radios: type -> { blocked = bool, hard = bool }.
local present = {}
local ready = false
local rfkillWwan = false -- rfkill exposes a wwan switch
local nmWwan = false -- wwan is NetworkManager's switch (a modem with no rfkill switch)
local nmRadio = nil -- that switch's state, from the last refresh

-- Connected networks and devices per radio type: type -> { name, ... }.
local connections = {}
local refreshing = false
local refreshAgain = false
local nextWaiters = {} -- callbacks for the merged rerun

-- One mutating command at a time; see run().
local queue = {}
local busy = false

local reblocks = {} -- type -> times re-blocked this flight (not persisted)
local gaveUp = {} -- type -> true once MAX_REBLOCKS was hit this flight

local lastEncoded = nil
local syncSeq = 0

local function contains(list, x)
  for _, v in ipairs(list) do
    if v == x then
      return true
    end
  end
  return false
end

local function removeFrom(list, x)
  for i = #list, 1, -1 do
    if list[i] == x then
      table.remove(list, i)
    end
  end
end

local function asTable(v)
  return type(v) == "table" and v or {}
end

local function stringList(v)
  local out = {}
  for _, x in ipairs(asTable(v)) do
    if type(x) == "string" and not contains(out, x) then
      table.insert(out, x)
    end
  end
  return out
end

local function boolMap(v)
  local out = {}
  for k, x in pairs(asTable(v)) do
    if type(k) == "string" and type(x) == "boolean" then
      out[k] = x
    end
  end
  return out
end

local function save()
  if not DATA then
    return
  end
  local encoded = noctalia.json.encode(cfg)
  if encoded then
    noctalia.writeFile(DATA, encoded)
  end
end

local function load()
  if not DATA then
    return
  end
  local raw = noctalia.readFile(DATA)
  local stored = raw and noctalia.json.decode(raw)
  if type(stored) ~= "table" then
    return
  end
  cfg.airplane = stored.airplane == true
  cfg.affected = stringList(stored.affected)
  cfg.left = stringList(stored.left)
  cfg.saved = boolMap(stored.saved)
  cfg.allowed = boolMap(stored.allowed)
  legacyRestore = cfg.airplane and stored.version == nil and next(cfg.saved) == nil
end

-- `restoreOn` is whether the radio will be on after airplane mode turns off. It is only set
-- while airplane mode is on and the radio has a saved record.
local function describe(types)
  local out = {}
  for _, t in ipairs(types) do
    local radio = present[t]
    if radio then
      local item = { type = t, blocked = radio.blocked, hard = radio.hard }
      if not radio.blocked then
        item.names = connections[t]
      end
      if cfg.airplane and cfg.saved[t] ~= nil then
        item.restoreOn = not cfg.saved[t]
      end
      table.insert(out, item)
    end
  end
  return out
end

local function buildModel()
  return {
    airplane = cfg.airplane,
    ready = ready,
    affected = describe(cfg.affected),
    left = describe(cfg.left),
    sync = syncSeq,
  }
end

-- Skips republishing an identical model so the widget and panel don't re-render for nothing.
-- Bumping `syncSeq` (see afterCommand) makes the next publish go out regardless.
local function publish()
  local model = buildModel()
  local encoded = noctalia.json.encode(model)
  if encoded and encoded == lastEncoded then
    return model
  end
  lastEncoded = encoded
  noctalia.state.set("model", model)
  return model
end

local function log(event)
  noctalia.log(event .. ": " .. radioInfo.summary(buildModel()))
end

local function readTrim(path)
  local raw = noctalia.readFile(path)
  return raw and noctalia.string.trim(raw)
end

-- Reads every rfkill device from sysfs and merges them per type: a type is "blocked" only if
-- all its devices are soft-blocked, and "hard" only if all its devices are hard-blocked.
-- Returns the radios and the order their types were first seen. Sync reads are fine here:
-- these are a few tiny sysfs attributes.
local function readRfkill()
  local radios, order = {}, {}
  local names = noctalia.listDir(SYSFS)
  if type(names) ~= "table" then
    return radios, order
  end
  table.sort(names)

  for _, name in ipairs(names) do
    if string.find(name, "^rfkill%d+$") then
      local base = SYSFS .. "/" .. name
      local kind = readTrim(base .. "/type")
      local soft = readTrim(base .. "/soft")
      local hard = readTrim(base .. "/hard")
      if kind and kind ~= "" and soft and hard then
        kind = TYPE_ALIASES[kind] or kind
        local radio = radios[kind]
        if not radio then
          radio = { blocked = true, hard = true }
          radios[kind] = radio
          table.insert(order, kind)
        end
        radio.blocked = radio.blocked and soft == "1"
        radio.hard = radio.hard and hard == "1"
      end
    end
  end
  return radios, order
end

-- Puts a newly seen radio type into a section. Returns true if the sections changed.
local function place(t)
  local changed = false
  if CELLULAR[t] and contains(cfg.left, t) then
    removeFrom(cfg.left, t)
    changed = true
  end
  if not contains(cfg.affected, t) and not contains(cfg.left, t) then
    table.insert(DEFAULT_IGNORED[t] and cfg.left or cfg.affected, t)
    changed = true
  end
  return changed
end

-- Re-reads the radios from sysfs (plus the last known NetworkManager modem switch) and
-- publishes. Returns true if any radio appeared, disappeared or changed state.
local function commit()
  local radios, order = readRfkill()

  rfkillWwan = radios.wwan ~= nil
  nmWwan = false
  if not rfkillWwan and nmRadio then
    radios.wwan = { blocked = nmRadio.blocked, hard = nmRadio.hard }
    table.insert(order, "wwan")
    nmWwan = true
  end

  local changed = false
  for t, r in pairs(radios) do
    local old = present[t]
    if not old or old.blocked ~= r.blocked or old.hard ~= r.hard then
      changed = true
    end
  end
  for t in pairs(present) do
    if not radios[t] then
      changed = true
    end
  end

  present = radios
  ready = true

  local placed = false
  for _, t in ipairs(order) do
    if place(t) then
      placed = true
    end
  end
  if placed then
    save()
  end
  publish()
  return changed
end

-- Runs a lookup command with a timeout so a hung tool can't stall refreshes forever.
local function lookup(argv, callback)
  local full = {}
  if HAS_TIMEOUT then
    table.insert(full, "timeout")
    table.insert(full, LOOKUP_TIMEOUT)
  end
  for _, a in ipairs(argv) do
    table.insert(full, a)
  end
  return noctalia.runAsync(full, callback)
end

-- LC_ALL=C keeps nmcli's "enabled"/"disabled" and state words untranslated.
local function nmcli(args, callback)
  local argv = { "env", "LC_ALL=C", "nmcli" }
  for _, a in ipairs(args) do
    table.insert(argv, a)
  end
  return lookup(argv, callback)
end

-- Splits one line of `nmcli -t` output on unescaped colons and unescapes \: and \\.
local function splitNm(line)
  local fields, current = {}, {}
  local i = 1
  while i <= #line do
    local c = string.sub(line, i, i)
    if c == "\\" then
      table.insert(current, string.sub(line, i + 1, i + 1))
      i += 2
    elseif c == ":" then
      table.insert(fields, table.concat(current))
      current = {}
      i += 1
    else
      table.insert(current, c)
      i += 1
    end
  end
  table.insert(fields, table.concat(current))
  return fields
end

local function addName(found, t, name)
  found[t] = found[t] or {}
  table.insert(found[t], name)
end

local settle -- forward declaration; defined after the command handlers

-- Looks up what each radio is connected to, and NetworkManager's WWAN switch for modems that
-- rfkill doesn't expose (many MBIM/QMI modems). Overlapping requests are merged into a single
-- rerun. Settles with the result. `callback`, if given, runs after a lookup that started after
-- this call has finished.
local function refresh(callback)
  if refreshing then
    refreshAgain = true
    if callback then
      table.insert(nextWaiters, callback)
    end
    return
  end
  refreshing = true
  local myWaiters = nextWaiters
  nextWaiters = {}
  if callback then
    table.insert(myWaiters, callback)
  end

  local found = {}
  local modemSwitch = nil
  local pending = 2
  local function finished()
    pending -= 1
    if pending > 0 then
      return
    end
    connections = found
    nmRadio = modemSwitch
    refreshing = false
    if refreshAgain then
      refreshAgain = false
      refresh()
    end
    for _, cb in ipairs(myWaiters) do
      cb()
    end
    settle()
  end

  -- Lines look like "wifi:connected:Too Many Trees"; the state can also be
  -- "connected (externally)". A gsm/cdma line means NetworkManager manages a modem.
  local nmStarted = HAS_NMCLI
    and nmcli({ "-t", "-f", "TYPE,STATE,CONNECTION", "device" }, function(res)
      local modem = false
      if res.exitCode == 0 then
        for line in string.gmatch(res.stdout, "[^\n]+") do
          local fields = splitNm(line)
          local t = NM_TYPES[fields[1]]
          local state, name = fields[2], fields[3]
          if t == "wwan" then
            modem = true
          end
          if t and name and name ~= "" and state and string.find(state, "^connected") then
            addName(found, t, name)
          end
        end
      end
      if not modem or rfkillWwan then
        finished()
        return
      end
      local queried = nmcli({ "-t", "-f", "WWAN,WWAN-HW", "radio" }, function(r)
        local sw, hw = string.match(noctalia.string.trim(r.stdout), "^([^:]*):([^:]*)$")
        if r.exitCode == 0 and sw then
          modemSwitch = { blocked = sw ~= "enabled", hard = hw ~= "enabled" }
        end
        finished()
      end)
      if not queried then
        finished()
      end
    end)
  if not nmStarted then
    finished()
  end

  -- Lines look like "Device 00:23:10:01:3C:EE JLab JBuds Air Executive".
  local btStarted = HAS_BTCTL
    and lookup({ "bluetoothctl", "devices", "Connected" }, function(res)
      if res.exitCode == 0 then
        for line in string.gmatch(res.stdout, "[^\n]+") do
          local name = string.match(noctalia.string.trim(line), "^Device%s+%S+%s+(.+)$")
          if name then
            addName(found, "bluetooth", name)
          end
        end
      end
      finished()
    end)
  if not btStarted then
    finished()
  end
end

local function notifyFailure(label, stderr)
  noctalia.notifyError(
    noctalia.tr("airplane.title"),
    noctalia.tr("errors.command_failed", { command = label, error = noctalia.string.trim(stderr or "") })
  )
end

-- `wanted` maps radio type -> true to soft-block it or false to unblock it. Types that aren't
-- present are skipped. rfkill types are batched into one `rfkill block` and one
-- `rfkill unblock`; a NetworkManager modem uses `nmcli radio wwan`. Marks the service busy and
-- calls `done(ok)` once every command has finished (ok is false if any failed to start or exit 0).
local function applyBlocks(wanted, done)
  local block, unblock, nm = {}, {}, nil
  for t, b in pairs(wanted) do
    if present[t] then
      if t == "wwan" and nmWwan then
        nm = b
      else
        table.insert(b and block or unblock, t)
      end
    end
  end
  table.sort(block)
  table.sort(unblock)

  local cmds = {}
  if #block > 0 then
    table.insert(cmds, { "rfkill", "block", table.unpack(block) })
  end
  if #unblock > 0 then
    table.insert(cmds, { "rfkill", "unblock", table.unpack(unblock) })
  end
  if nm ~= nil then
    table.insert(cmds, { "nmcli", "radio", "wwan", nm and "off" or "on" })
  end
  if #cmds == 0 then
    done(true)
    return
  end

  busy = true
  local pending = #cmds
  local ok = true
  local function finished()
    pending -= 1
    if pending > 0 then
      return
    end
    if nm ~= nil then
      -- The modem switch is only known through nmcli; stay busy until it has been read again,
      -- or enforcement would see the old state.
      refresh(function()
        busy = false
        done(ok)
      end)
    else
      busy = false
      done(ok)
    end
  end

  for _, argv in ipairs(cmds) do
    local label = table.concat(argv, " ")
    local started = noctalia.runAsync(argv, function(res)
      if res.exitCode ~= 0 then
        ok = false
        notifyFailure(label, res.stderr)
      end
      finished()
    end)
    if not started then
      ok = false
      notifyFailure(label, "")
      finished()
    end
  end
end

-- Every command ends by calling `done(needsSync)`. `needsSync` is true when the command was
-- refused, did nothing, or a tool failed: the next publish then carries a new `sync` value so a
-- panel control the user flipped snaps back to the real state. Then settle (re-read, enforce,
-- run the next command).
local function afterCommand(needsSync)
  if needsSync then
    syncSeq += 1
  end
  settle()
end

local function afterBlocks(done)
  return function(ok)
    done(not ok)
  end
end

-- Turning on records each affected radio's soft-blocked state and blocks them. Turning off
-- restores those records. See docs/architecture.md, "Airplane mode lifecycle".
local function setAirplane(on, done)
  if on == cfg.airplane then
    done(true)
    return
  end
  commit()

  local wanted = {}
  if on then
    cfg.saved, cfg.allowed = {}, {}
    reblocks, gaveUp = {}, {}
    for _, t in ipairs(cfg.affected) do
      if present[t] then
        cfg.saved[t] = present[t].blocked
        wanted[t] = true
      end
    end
  else
    if legacyRestore then
      for _, t in ipairs(cfg.affected) do
        wanted[t] = false
      end
    else
      wanted = cfg.saved
    end
    legacyRestore = false
    cfg.saved, cfg.allowed = {}, {}
  end

  cfg.airplane = on
  save()
  publish()
  log(on and "airplane mode turned on" or "airplane mode turned off")
  applyBlocks(wanted, afterBlocks(done))
end

-- A manual radio switch from the panel. While airplane mode is on, a change to an affected radio
-- is an in-flight edit: it becomes the radio's restore record, and turning it on exempts it
-- from enforcement for the rest of the flight. Cellular radios can't be turned on mid-flight.
local function setRadio(t, blocked, done)
  if not present[t] or (cfg.airplane and CELLULAR[t] and not blocked) then
    done(true)
    return
  end
  if cfg.airplane and contains(cfg.affected, t) then
    cfg.saved[t] = blocked
    cfg.allowed[t] = (not blocked) or nil
    save()
  end
  applyBlocks({ [t] = blocked }, afterBlocks(done))
end

-- Moves a radio between sections. While airplane mode is on, moving a radio into "affected"
-- records its state and blocks it right away; moving it out drops its record and leaves it as is.
local function move(t, section, done)
  if not present[t] or (section ~= "affected" and section ~= "left") or (CELLULAR[t] and section == "left") then
    done(true)
    return
  end
  removeFrom(cfg.affected, t)
  removeFrom(cfg.left, t)
  table.insert(cfg[section], t)

  local wanted = {}
  if cfg.airplane then
    if section == "affected" then
      cfg.saved[t] = present[t].blocked
      cfg.allowed[t] = nil
      wanted[t] = true
    else
      cfg.saved[t] = nil
      cfg.allowed[t] = nil
    end
  end
  save()
  publish()
  applyBlocks(wanted, afterBlocks(done))
end

local function runCommand(cmd, done)
  if cmd.action == "toggle" then
    setAirplane(not cfg.airplane, done)
  elseif cmd.action == "set" then
    setAirplane(cmd.value == true, done)
  elseif cmd.action == "radio" and type(cmd.type) == "string" then
    setRadio(cmd.type, cmd.blocked == true, done)
  elseif cmd.action == "move" and type(cmd.type) == "string" then
    move(cmd.type, cmd.section, done)
  else
    done(true)
  end
end

-- While airplane mode is on, blocks any affected radio that is on without the user's say-so:
-- after a reboot, resume, the laptop's airplane key, another app, or a newly plugged-in radio.
-- Returns true if it started blocking something.
local function enforce()
  if not cfg.airplane or busy then
    return false
  end
  local wanted, any = {}, false
  for _, t in ipairs(cfg.affected) do
    local radio = present[t]
    if radio and not radio.blocked and not cfg.allowed[t] and not gaveUp[t] then
      if cfg.saved[t] == nil then
        cfg.saved[t] = false -- a radio that appeared mid-flight was on; restore it on
      end
      reblocks[t] = (reblocks[t] or 0) + 1
      if reblocks[t] > MAX_REBLOCKS then
        gaveUp[t] = true
        noctalia.notifyError(
          noctalia.tr("airplane.title"),
          noctalia.tr("errors.keeps_turning_on", { radio = radioInfo.label(t) })
        )
      else
        wanted[t] = true
        any = true
      end
    end
  end
  if not any then
    return false
  end
  save()
  log("re-blocking radios turned on during airplane mode")
  applyBlocks(wanted, afterBlocks(afterCommand))
  return true
end

-- Runs after every command, refresh and radio change: enforces airplane mode, then starts the
-- next queued command. Only one blocking operation is ever in flight, so each one sees the
-- radio state the previous one left behind.
function settle()
  if busy then
    return
  end
  commit()
  if enforce() then
    return
  end
  local cmd = table.remove(queue, 1)
  if cmd then
    runCommand(cmd, afterCommand)
  end
end

-- noctalia.state survives a service restart, so the last command from before this start may
-- still be there (and may be delivered to the watcher). Ignore exactly that command, matched by
-- its sender counter and timestamp. nowMs is a wall clock, so comparing timestamps against the
-- start time is not reliable.
local stale = {
  ["cmd.widget"] = noctalia.state.get("cmd.widget"),
  ["cmd.panel"] = noctalia.state.get("cmd.panel"),
}

local function watchCommands(key)
  noctalia.state.watch(key, function(cmd)
    if type(cmd) ~= "table" then
      return
    end
    local old = stale[key]
    if old ~= nil then
      local isStale = type(old) == "table" and old.n == cmd.n and old.t == cmd.t
      stale[key] = nil
      if isStale then
        return
      end
    end
    if cmd.action == "refresh" then
      commit()
      refresh()
      return
    end
    if #queue >= MAX_QUEUE then
      noctalia.log("command queue full; dropped " .. tostring(cmd.action))
      syncSeq += 1
      publish()
      return
    end
    table.insert(queue, cmd)
    settle()
  end)
end

load()
commit()
refresh() -- settles (and so enforces a saved airplane mode) once the first lookup finishes
log("plugin loaded")

-- Runs only when the user explicitly enables the plugin, not on every start.
function onEnable()
  log("plugin enabled")
end

-- Radios can change while suspended; re-read them and re-apply airplane mode.
function onResume()
  commit()
  refresh()
end

-- `reason` is "disable", "uninstall", "reload" or "shutdown".
function onExit(_signal, reason)
  log("plugin stopping (" .. (reason or "unknown") .. ")")
end

-- `noctalia msg plugin flaveraid/airplane-mode:service all <event>` with event
-- "toggle", "on" or "off", e.g. for a compositor key binding.
function onIpc(event, _payload)
  local cmd
  if event == "toggle" then
    cmd = { action = "toggle" }
  elseif event == "on" or event == "off" then
    cmd = { action = "set", value = event == "on" }
  else
    noctalia.log("unknown ipc event: " .. tostring(event))
    return
  end
  if #queue < MAX_QUEUE then
    table.insert(queue, cmd)
    settle()
  end
end

watchCommands("cmd.widget")
watchCommands("cmd.panel")

-- Any line from `rfkill event` means a radio may have changed (it also prints one line per
-- device when it starts). Re-reading sysfs is cheap and publish() drops unchanged models. A real
-- change can connect or disconnect things and may need enforcing, so refresh then.
if not noctalia.runStream(retrying("rfkill event"), function(_line)
  if commit() then
    settle() -- enforce right away instead of waiting for the lookups
    refresh()
  end
end) then
  noctalia.log("could not start the rfkill event stream; radio changes made elsewhere won't be seen")
end

-- Any line from `nmcli monitor` means a connection or NetworkManager switch changed. A burst of
-- lines is merged by refresh() into at most one extra lookup. Bluetooth connections aren't
-- reported by either stream, so they are only looked up on the events above and when the panel
-- opens.
if HAS_NMCLI then
  noctalia.runStream(retrying("nmcli monitor"), function(_line)
    refresh()
  end)
end
