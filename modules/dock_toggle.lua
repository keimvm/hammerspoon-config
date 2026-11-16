-- Dock Toggle。最前面アプリの Dock アイコンをクリックすると、そのアプリを非表示にする。
-- 表示と再表示は Dock 本来の動きに任せ、ここでは隠すクリックだけを止める。
local apps = require("modules.apps")
local ax = require("modules.ax")

local M = {}

local DOCK_BUNDLE_ID = "com.apple.dock"
local MODIFIERS = { "cmd", "alt", "ctrl", "shift" }

local tap
local dockPid, dockElement
local swallowMouseUp = false

function M.compile(value, at)
  if value == nil then return false end
  return at:boolean(value) and value
end

-- Dock の要素は Dock が再起動すると無効になるため、pid が変わったら取り直す。
local function currentDockElement()
  local dock = hs.application.applicationsForBundleID(DOCK_BUNDLE_ID)[1]
  if not dock then return nil end

  local pid = dock:pid()
  if pid ~= dockPid or not dockElement then
    dockPid = pid
    dockElement = ax.application(dock)
  end
  return dockElement
end

local function hasModifier(event)
  local flags = event:getFlags()
  for _, name in ipairs(MODIFIERS) do
    if flags[name] then return true end
  end
  return false
end

-- AXURL は文字列か { url = ... } で返る。比較できるよう、末尾の / を除いたパスにする。
local function bundlePath(value)
  local url = type(value) == "table" and (value.filePath or value.url) or value
  if type(url) ~= "string" then return nil end

  local path = url:gsub("^file://", ""):gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  return (path:gsub("/+$", ""))
end

-- point にアプリの Dock アイコンがあれば、そのアプリのバンドルのパスを返す。
-- アプリは名前でなくパスで見分ける。Dock の表示名とアプリ名が違うアプリがあるため。
local function dockItemPathAt(point)
  local dock = currentDockElement()
  if not dock then return nil end

  -- Dock のプロセスだけを調べる。カーソルの下のアプリが応答しなくても待たされない。
  local item = ax.bounded(dock:elementAtPosition(point))
  if not item then return nil end
  if item:attributeValue("AXRole") ~= "AXDockItem" then return nil end
  if item:attributeValue("AXSubrole") ~= "AXApplicationDockItem" then return nil end
  return bundlePath(item:attributeValue("AXURL"))
end

-- path が最前面アプリのもので、そのウィンドウが前面に出ていれば、隠すアプリを返す。
-- ウィンドウがない・最小化中は Dock 本来の動き（新しく開く・元に戻す）に任せる。
local function appToHide(path)
  local app = hs.application.frontmostApplication()
  if not (app and path and bundlePath(apps.path(app)) == path) then return nil end

  -- hs.application / hs.window の問い合わせには上限を付けられないため、AX の属性で調べる。
  local element = ax.application(app)
  local window = element and ax.child(element, "AXFocusedWindow")
  if not window or window:attributeValue("AXMinimized") ~= false then return nil end
  if not hs.window.filter.allowedWindowRoles[window:attributeValue("AXSubrole")] then return nil end
  return app
end

local function onMouseDown(event)
  swallowMouseUp = false
  if hasModifier(event) then return false end

  local app = appToHide(dockItemPathAt(event:location()))
  if not app then return false end

  -- 押下だけを止めると Dock が押されたままになるため、対応する離しも止める。
  swallowMouseUp = true
  -- 隠すのは eventtap のコールバックを抜けてから。
  hs.timer.doAfter(0, function() apps.hide(app) end)
  return true
end

local function onMouseUp()
  if not swallowMouseUp then return false end
  swallowMouseUp = false
  return true
end

function M.start(enabled)
  if not enabled or tap then return end

  local types = hs.eventtap.event.types
  tap = hs.eventtap.new({ types.leftMouseDown, types.leftMouseUp }, function(event)
    if event:getType() == types.leftMouseDown then return onMouseDown(event) end
    return onMouseUp()
  end)
  tap:start()
end

return M
