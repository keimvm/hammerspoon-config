-- Scope。Hotkey が有効な範囲を、only / except に書いた App Name で表す。
local apps = require("modules.apps")

local M = {}

-- App Name 1つ、または App Name のリストを受け付ける。
local function appList(value, at)
  if type(value) == "string" then
    if not at:string(value) then return nil end
    value = { value }
  end
  if not at:list(value) then return nil end
  if #value == 0 then
    at:add("アプリ名を1つ以上指定してください")
    return nil
  end

  local names, keys, valid = {}, {}, true
  for index, name in ipairs(value) do
    if not at:at(index):string(name) then
      valid = false
    elseif not keys[apps.key(name)] then
      keys[apps.key(name)] = true
      table.insert(names, name)
    end
  end
  if valid then return names, keys end
end

-- 設定の1項目から Scope を作る。範囲の指定がなければ nil（どのアプリでも有効）。
-- 2つ目の戻り値は、範囲を読み取れたかどうか。問題は at に報告する。
function M.compile(entry, at)
  if entry.only ~= nil and entry.except ~= nil then
    at:add("only と except は同時に指定できません")
    return nil, false
  end
  local kind = entry.only ~= nil and "only" or entry.except ~= nil and "except" or nil
  if not kind then return nil, true end

  local names, keys = appList(entry[kind], at:at(kind))
  if not names then return nil, false end
  return { kind = kind, names = names, keys = keys }, true
end

-- appKeys は最前面アプリを指すキーの一覧（apps.keysOf）。不明なら空。
function M.includes(scope, appKeys)
  if not scope then return true end
  local listed = false
  for _, key in ipairs(appKeys) do
    if scope.keys[key] then
      listed = true
      break
    end
  end
  if scope.kind == "only" then return listed end
  return not listed
end

-- 2つの範囲に、両方の Hotkey が同時に有効になるアプリがあるか。
-- 書かれた名前で比べるため、同じアプリを表示名とファイル名で書き分けた重なりは見つけられない。
function M.overlaps(a, b)
  if not a or not b then return true end
  if a.kind == "except" and b.kind == "except" then return true end
  if a.kind == "only" and b.kind == "only" then
    for key in pairs(a.keys) do
      if b.keys[key] then return true end
    end
    return false
  end
  local only, except = a, b
  if a.kind ~= "only" then only, except = b, a end
  for key in pairs(only.keys) do
    if not except.keys[key] then return true end
  end
  return false
end

-- 画面に出す説明（例: Google Chrome のみ）。範囲がなければ nil。
function M.describe(scope)
  if not scope then return nil end
  local names = table.concat(scope.names, "、")
  if scope.kind == "only" then return names .. " のみ" end
  return names .. " 以外"
end

return M
