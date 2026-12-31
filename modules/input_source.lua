-- 対象アプリが最前面になったとき、英数・かなキーを送って Input Source を切り替える。
local apps = require("modules.apps")
local fetch = require("modules.fetch")
local frontmost = require("modules.frontmost")
local report = require("modules.report")

local M = {}

-- JIS キーボードの英数・かなキーのキーコード。
local SOURCE_KEY_CODES = { eisu = 0x66, kana = 0x68 }
local SOURCES = { "eisu", "kana" }

-- 設定を「App Name のキー → 送るキーコード」の対応にする。設定がなければ nil。
function M.compile(config, at)
  if config == nil then return nil end
  if not at:table(config) then return nil end

  local sources = {}
  for source in pairs(config) do table.insert(sources, source) end
  table.sort(sources, function(a, b) return tostring(a) < tostring(b) end)

  local keyCodes, owners = {}, {}
  for _, source in ipairs(sources) do
    local sourceAt = at:at(tostring(source))
    if not SOURCE_KEY_CODES[source] then
      sourceAt:add("eisu か kana を指定してください" .. report.hint(tostring(source), SOURCES))
    elseif sourceAt:list(config[source]) then
      for index, name in ipairs(config[source]) do
        local nameAt = sourceAt:at(index)
        if nameAt:string(name) then
          local key = apps.key(name)
          if owners[key] then
            nameAt:add(name .. " は " .. owners[key] .. " にもあります")
          else
            owners[key] = nameAt.path
            keyCodes[key] = SOURCE_KEY_CODES[source]
          end
        end
      end
    end
  end
  return keyCodes
end

-- 対象のアプリがなければ、最前面アプリを購読しない。
function M.start(keyCodes)
  if not keyCodes or next(keyCodes) == nil then return end

  frontmost.subscribe(function(app)
    if fetch.isReturningTo(app) then return end
    for _, key in ipairs(apps.keysOf(app)) do
      local keyCode = keyCodes[key]
      if keyCode then
        hs.eventtap.keyStroke({}, keyCode, 0)
        return
      end
    end
  end)
end

return M
