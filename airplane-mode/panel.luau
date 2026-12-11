--!nonstrict
-- Airplane Mode panel. Renders the "model" published by service.luau and sends commands back
-- through noctalia.state. Each radio row has an arrow that moves it between the "affected"
-- and "left" sections, and a toggle that reflects its real rfkill state (on = not blocked).

local radios = require("./radios.luau")

-- Mirrors CELLULAR in service.luau, which enforces these rules. The panel only disables the
-- matching controls.
local CELLULAR = { wwan = true }

local model = noctalia.state.get("model")
local open = false
local n = 0

local function send(cmd)
  n += 1
  cmd.n = n
  cmd.t = noctalia.nowMs() -- n and t make every command a distinct value (and let the service spot a stale one)
  noctalia.state.set("cmd.panel", cmd)
end

local function radioRow(item, section, airplane)
  local affected = section == "affected"
  local cellular = CELLULAR[item.type] == true

  local name = radios.label(item.type)
  if item.hard then
    name = name .. "  " .. noctalia.tr("row.hard_blocked")
  end

  local detail = item.type
  if item.names then
    detail = detail .. ": " .. table.concat(item.names, ", ")
  end

  local moveTooltip = noctalia.tr(affected and "row.move_ignore" or "row.move_apply")
  if cellular then
    moveTooltip = noctalia.tr("row.move_cellular")
  end

  return ui.row({
    key = "row-" .. item.type,
    gap = 8,
    align = "center",
    paddingH = 14,
    paddingV = 8,
    radius = 14,
    fill = "surface_container/0.6",
  }, {
    ui.glyph({ name = radios.icons[item.type] or "radio", size = 16 }),
    ui.column({ gap = 1, flexGrow = 1, align = "start" }, {
      ui.label({ text = name, maxLines = 1 }),
      ui.label({ text = detail, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
    ui.button({
      key = "move-" .. item.type,
      glyph = cellular and "lock" or (affected and "arrow-down" or "arrow-up"),
      variant = "ghost",
      controlSize = "sm",
      enabled = not cellular,
      tooltip = moveTooltip,
      onClick = function()
        send({ action = "move", type = item.type, section = affected and "left" or "affected" })
      end,
    }),
    ui.toggle({
      key = "toggle-" .. item.type,
      checked = not item.blocked,
      enabled = not item.hard and not (cellular and airplane),
      onChange = function(value)
        send({ action = "radio", type = item.type, blocked = value ~= "true" })
      end,
    }),
  })
end

local function sectionView(key, items, airplane)
  local children = {
    ui.label({ text = noctalia.tr("sections." .. key .. ".title"), fontSize = 16, fontWeight = "bold" }),
    ui.label({ text = noctalia.tr("sections." .. key .. ".hint"), fontSize = 12, color = "on_surface_variant" }),
  }
  for _, item in ipairs(items) do
    table.insert(children, radioRow(item, key, airplane))
  end
  if #items == 0 then
    table.insert(children, ui.label({ text = noctalia.tr("panel.empty_section"), fontSize = 12, color = "on_surface_variant" }))
  end
  return ui.column({ key = "section-" .. key, gap = 6 }, children)
end

local function airplaneCard(airplane)
  return ui.row({
    key = "main-card",
    gap = 12,
    align = "center",
    padding = 14,
    radius = 14,
    fill = "surface_container/0.6",
  }, {
    ui.glyph({ name = "plane", size = 28, color = airplane and "primary" or "on_surface" }),
    ui.column({ gap = 2, flexGrow = 1, align = "start" }, {
      ui.label({ text = noctalia.tr("panel.toggle_title"), fontSize = 16, fontWeight = "bold" }),
      ui.label({ text = radios.state(airplane), fontSize = 12, color = "on_surface_variant" }),
    }),
    ui.toggle({
      key = "main-toggle",
      checked = airplane,
      onChange = function(value)
        send({ action = "set", value = value == "true" })
      end,
    }),
  })
end

local function header()
  return ui.row({ gap = 6, align = "center" }, {
    ui.label({ text = noctalia.tr("panel.title"), fontSize = 16, fontWeight = "bold" }),
    ui.spacer({ flexGrow = 1 }),
    ui.button({ glyph = "close", variant = "ghost", controlSize = "sm", onClick = "onCloseClicked" }),
  })
end

local function build()
  local airplane = model ~= nil and model.airplane == true

  local body
  if not model or not model.ready then
    body = { ui.label({ text = noctalia.tr("panel.reading"), color = "on_surface_variant" }) }
  elseif #model.affected == 0 and #model.left == 0 then
    body = { ui.label({ text = noctalia.tr("panel.no_radios"), color = "on_surface_variant" }) }
  else
    body = {
      sectionView("affected", model.affected, airplane),
      sectionView("left", model.left, airplane),
    }
  end

  return ui.column({ gap = 12, padding = 16, flexGrow = 1 }, {
    header(),
    airplaneCard(airplane),
    ui.scroll({ flexGrow = 1, gap = 14, padding = 0, align = "stretch" }, body),
  })
end

local function render()
  if open then
    panel.render(build())
  end
end

function onCloseClicked()
  panel.close()
end

-- Asks the service for a fresh read of the radios when the panel opens.
function onOpen(_context)
  open = true
  model = noctalia.state.get("model")
  noctalia.log("panel opened: " .. radios.summary(model))
  render()
  send({ action = "refresh" })
end

function onClose()
  open = false
  noctalia.log("panel closed: " .. radios.summary(model))
end

noctalia.state.watch("model", function(value)
  model = value
  render()
end)
