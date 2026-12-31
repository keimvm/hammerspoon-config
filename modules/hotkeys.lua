-- config.hotkeys の検証と登録。各 Hotkey は Chord と Action を1つずつ持つ。
local appSwitcher = require("modules.app_switcher")
local apps = require("modules.apps")
local chord = require("modules.chord")
local commands = require("modules.commands")
local fetch = require("modules.fetch")
local frontmost = require("modules.frontmost")
local report = require("modules.report")
local scope = require("modules.scope")
local ui = require("modules.ui")

local M = {}

local ACTION_NAMES = { "send", "app", "reservePaste", "bringBack", "run", "block" }
local FIELDS = { "send", "app", "reservePaste", "bringBack", "run", "block", "once", "only", "except", "label" }
-- hs.hotkey は、他のアプリや macOS が使っている組み合わせを有効にできないと nil を返す。
local IN_USE = "他のアプリか macOS が使っている可能性があります"

local function flag(name)
  return function(value, at)
    if value == true then return true end
    at:add(name .. " = true と書いてください")
  end
end

-- Action ごとの定義。Action を足すときは、ここに1つ足して ACTION_NAMES と FIELDS に名前を加える。
--   compile(value, at): 設定の値を target（実行に使う形）へ変換する。問題は at に報告して nil を返す。
--   label(hotkey): コマンドパレットに出す既定の名前。
--   handler(hotkey): Hotkey が押されたときに呼ぶ関数を作る。
local ACTIONS = {
  send = {
    compile = function(value, at)
      local target, problem = chord.parse(value, { allowFn = true })
      if not target then at:add(problem) end
      return target
    end,
    label = function(hotkey) return chord.display(hotkey.target) .. " を送る" end,
    handler = function(hotkey)
      local target = hotkey.target
      return function() hs.eventtap.keyStroke(target.mods, target.key, 0) end
    end,
  },

  app = {
    compile = function(value, at)
      if at:string(value) then return value end
    end,
    label = function(hotkey) return hotkey.target .. " に切り替え" end,
    handler = function(hotkey)
      return function() appSwitcher.toggleOrCycle(hotkey.target) end
    end,
  },

  reservePaste = {
    compile = flag("reservePaste"),
    label = function() return "貼り付けを予約・解除" end,
    handler = function(hotkey)
      return function() fetch.toggleReservation(hotkey.chord) end
    end,
  },

  bringBack = {
    compile = flag("bringBack"),
    label = function() return "選択したものを持ち帰る" end,
    handler = function(hotkey)
      return function() fetch.bringBack(hotkey.chord) end
    end,
  },

  -- target は Command の id か、設定に書かれた関数。
  run = {
    compile = function(value, at)
      if type(value) == "function" or (type(value) == "string" and commands.get(value)) then return value end
      if type(value) == "string" then
        at:add("不明な Command です: " .. value .. report.hint(value, commands.ids()))
      else
        at:add("Command 名（" .. table.concat(commands.ids(), " / ") .. "）か関数を指定してください")
      end
    end,
    label = function(hotkey)
      if type(hotkey.target) == "string" then return commands.get(hotkey.target).label end
      return "カスタム動作"
    end,
    handler = function(hotkey)
      local fn = hotkey.target
      if type(fn) == "string" then fn = commands.get(fn).run end
      return function()
        local ok, err = xpcall(fn, debug.traceback)
        if not ok then ui.problems(hotkey.label .. " でエラーが起きました", { tostring(err) }) end
      end
    end,
  },

  block = {
    compile = flag("block"),
    label = function(hotkey) return chord.display(hotkey.chord) .. " を無効化" end,
    handler = function()
      return function() end
    end,
  },
}

-- 設定の1項目を Hotkey にする。問題は at に報告する。
-- 問題があっても読み取れた Chord と Scope は返し、重複の確認に使う。
local function compileEntry(entry, at)
  if not at:table(entry) then return nil end
  local problemsBefore = #at.problems
  at:fields(entry, FIELDS, 1)

  local hotkey = { path = at.path, once = entry.once == true }

  local parsed, chordProblem = chord.parse(entry[1])
  if parsed then
    hotkey.chord = parsed
  else
    at:add(chordProblem)
  end

  hotkey.scope, hotkey.scopeKnown = scope.compile(entry, at)

  local named = {}
  for _, name in ipairs(ACTION_NAMES) do
    if entry[name] ~= nil then table.insert(named, name) end
  end
  if #named == 0 then
    at:add("動作を1つ指定してください（" .. table.concat(ACTION_NAMES, " / ") .. "）")
  elseif #named > 1 then
    at:add("動作は1つだけ指定してください（" .. table.concat(named, " と ") .. "）")
  else
    hotkey.action = named[1]
    hotkey.target = ACTIONS[hotkey.action].compile(entry[hotkey.action], at:at(hotkey.action))
  end

  if entry.once ~= nil then
    local onceAt = at:at("once")
    if onceAt:boolean(entry.once) and hotkey.action and hotkey.action ~= "send" then
      onceAt:add("once は send と組み合わせて使います")
    end
  end

  if entry.label ~= nil then at:at("label"):string(entry.label) end

  -- 表示名は Chord と target から作るため、この項目に問題がなかったときだけ決める。
  if #at.problems == problemsBefore then
    hotkey.label = entry.label or ACTIONS[hotkey.action].label(hotkey)
  end
  return hotkey
end

-- 設定を Hotkey の一覧にする。Hotkey Identity が同じで Scope が重なる項目は、重複として報告する。
function M.compile(list, at)
  if list == nil then return {} end
  if not at:list(list) then return nil end

  local hotkeys, byIdentity = {}, {}
  local hasReservation, hasReturn
  for index, entry in ipairs(list) do
    local itemAt = at:at(index)
    local hotkey = compileEntry(entry, itemAt)
    if hotkey then
      if hotkey.action == "reservePaste" then hasReservation = true end
      if hotkey.action == "bringBack" then
        if hotkey.scope then itemAt:add("bringBack に only / except は使えません") end
        if hasReturn then itemAt:add("bringBack は1つだけ指定してください") end
        hasReturn = true
      end
      table.insert(hotkeys, hotkey)
    end

    if hotkey and hotkey.chord and hotkey.scopeKnown then
      local same = byIdentity[hotkey.chord.id] or {}
      byIdentity[hotkey.chord.id] = same
      for _, other in ipairs(same) do
        if scope.overlaps(hotkey.scope, other.scope) then
          itemAt:add(string.format(
            "%s は %s と重複しています。アプリごとに使い分けるなら only / except で範囲を分けてください",
            chord.display(hotkey.chord),
            other.path
          ))
          break
        end
      end
      table.insert(same, hotkey)
    end
  end
  if hasReservation ~= hasReturn then
    at:add("予約するキー（reservePaste = true）と持ち帰るキー（bringBack = true）は一緒に指定してください")
  end
  return hotkeys
end

-- パレットなどに出す説明（例: ⌘D · Google Chrome のみ）。
function M.describe(hotkey)
  local text = chord.display(hotkey.chord)
  if hotkey.action == "bringBack" then return text .. " · 予約中のみ" end
  local range = scope.describe(hotkey.scope)
  if range then text = text .. " · " .. range end
  return text
end

-- Hotkey が組み込みの Command を呼ぶなら、その id を返す。
function M.commandId(hotkey)
  if hotkey.action == "run" and type(hotkey.target) == "string" then return hotkey.target end
end

-- what は「登録」「有効に」など、できなかったこと。
local function failureText(hotkey, what, reason)
  return string.format("%s: %s を%sできませんでした（%s）", hotkey.path, chord.display(hotkey.chord), what, reason)
end

-- Scope つきの Hotkey を、最前面アプリに応じて有効・無効にする。
local function followFrontmost(scoped)
  frontmost.subscribe(function(app)
    local appKeys = apps.keysOf(app)
    -- 先に無効化してから有効化し、同じ組み合わせが同時に有効にならないようにする。
    for _, hotkey in ipairs(scoped) do
      if not scope.includes(hotkey.scope, appKeys) then hotkey.binding:disable() end
    end

    -- Scope つきの Hotkey は、有効にする時点で初めて失敗がわかる。Hotkey ごとに一度だけ知らせる。
    local failures = {}
    for _, hotkey in ipairs(scoped) do
      if scope.includes(hotkey.scope, appKeys) and not hotkey.binding:enable() and not hotkey.enableFailed then
        hotkey.enableFailed = true
        table.insert(failures, failureText(hotkey, "有効に", IN_USE))
      end
    end
    if #failures > 0 then ui.problems("有効にできなかった Hotkey があります", failures) end
  end)
end

-- M.compile が返した一覧から Hotkey を登録する。
-- 戻り値は登録できた Hotkey の一覧と、登録できなかった理由の一覧。
-- 登録できた Hotkey は run（押したときの動作）と binding（hs.hotkey）を持つ。
function M.start(hotkeys)
  local bound, failures, scoped = {}, {}, {}

  for _, hotkey in ipairs(hotkeys) do
    local run = ACTIONS[hotkey.action].handler(hotkey)
    local repeatFn = (hotkey.action == "send" and not hotkey.once) and run or nil
    -- Scope つきのキーと持ち帰るキーは、必要な間だけ有効にする。
    local bringBack = hotkey.action == "bringBack"
    local create = (hotkey.scope or bringBack) and hs.hotkey.new or hs.hotkey.bind
    local ok, binding = pcall(create, hotkey.chord.mods, hotkey.chord.key, run, nil, repeatFn)

    if ok and binding then
      hotkey.run, hotkey.binding = run, binding
      table.insert(bound, hotkey)
      if bringBack then fetch.start(binding, chord.display(hotkey.chord)) end
      if hotkey.scope then table.insert(scoped, hotkey) end
    else
      table.insert(failures, failureText(hotkey, "登録", ok and IN_USE or tostring(binding)))
    end
  end

  if #scoped > 0 then followFrontmost(scoped) end
  return bound, failures
end

return M
