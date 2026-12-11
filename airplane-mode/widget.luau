--!nonstrict
-- Airplane Mode bar widget. Left click toggles the panel, right click toggles airplane mode.
-- State comes from the "model" published by service.luau. The tooltip lists airplane mode
-- and every radio as "<name>  <status> -> <status after airplane mode turns off>".

local radios = require("./radios.luau")

-- Must match "<id>:panel" from plugin.toml.
local PANEL_ID = "flaveraid/airplane-mode:panel"

local model = nil
local n = 0

local function send(cmd)
  n += 1
  cmd.n = n
  cmd.t = noctalia.nowMs() -- n and t make every command a distinct value (and let the service spot a stale one)
  noctalia.state.set("cmd.widget", cmd)
end

local function tooltipRows(airplane)
  local rows = { { noctalia.tr("airplane.title"), radios.state(airplane) } }
  if model and model.ready then
    for _, section in ipairs({ model.affected, model.left }) do
      for _, item in ipairs(section) do
        local status = radios.state(not item.blocked)
        if item.restoreOn ~= nil then
          status = status .. " → " .. radios.state(item.restoreOn)
        end
        table.insert(rows, { radios.label(item.type), status })
      end
    end
  end
  return rows
end

local function render()
  local airplane = model ~= nil and model.airplane == true
  barWidget.setGlyph("plane")
  barWidget.setGlyphColor(airplane and "primary" or "on_surface")
  barWidget.setTooltip(tooltipRows(airplane))
end

local function apply(value)
  if type(value) == "table" then
    model = value
  end
  render()
end

noctalia.state.watch("model", apply)
apply(noctalia.state.get("model"))

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  send({ action = "toggle" })
end
