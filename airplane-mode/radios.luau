--!nonstrict
-- Shared by the service, the panel and the widget: translated radio names, On/Off text, radio
-- icons, and a one-line English state summary for logging.

local icons = {
  wlan = "wifi",
  bluetooth = "bluetooth",
  wwan = "antenna-bars-5",
  gps = "current-location",
  nfc = "nfc",
  fm = "radio",
  wimax = "broadcast",
  uwb = "radar",
}

-- Translated name of an rfkill type; types without a translation show their raw name.
local function label(t)
  local key = "radios." .. t
  local text = noctalia.tr(key)
  return text ~= key and text or t
end

-- Translated "On" / "Off".
local function state(on)
  return noctalia.tr(on and "state.on" or "state.off")
end

local function logOnOff(on)
  return on and "on" or "off"
end

-- e.g. "airplane=on affected=[wlan=off->on] ignored=[bluetooth=on]". A radio's status is its
-- current state, followed by "->" and the state it returns to when airplane mode turns off.
-- Log text is not translated.
local function summary(model)
  if type(model) ~= "table" then
    return "no state yet"
  end
  local function section(items)
    local parts = {}
    for _, item in ipairs(items or {}) do
      local text = item.type .. "=" .. logOnOff(not item.blocked)
      if item.restoreOn ~= nil then
        text = text .. "->" .. logOnOff(item.restoreOn)
      end
      if item.hard then
        text = text .. "(hardware blocked)"
      end
      table.insert(parts, text)
    end
    return "[" .. table.concat(parts, ", ") .. "]"
  end
  return "airplane=" .. logOnOff(model.airplane == true)
    .. " affected=" .. section(model.affected)
    .. " ignored=" .. section(model.left)
end

return { icons = icons, label = label, state = state, summary = summary }
