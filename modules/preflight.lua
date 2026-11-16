-- Config Preflight。副作用を起こす前に設定全体を検証し、各機能がそのまま適用できる Plan に変換する。
-- 問題は項目の場所とともにまとめて返す。設定データは変更せず、アプリがインストール済みかどうかは調べない。
local dockToggle = require("modules.dock_toggle")
local hotkeys = require("modules.hotkeys")
local inputSource = require("modules.input_source")
local remap = require("modules.remap")
local report = require("modules.report")

local M = {}

-- config.lua の項目と、それを受け持つモジュール。
-- 各モジュールは compile(value, at) で項目を検証して Plan の一部に変換し、start でそれを適用する。
local SECTIONS = {
  { name = "remap", module = remap },
  { name = "hotkeys", module = hotkeys },
  { name = "inputSource", module = inputSource },
  { name = "dockToggle", module = dockToggle },
}

-- 設定テーブルを Plan にする。問題が1つでもあれば nil と問題の一覧を返す。
function M.compile(config)
  local root = report.new()
  if type(config) ~= "table" then
    root:add("config.lua は設定のテーブルを return してください")
    return nil, root.problems
  end

  local names = {}
  for _, section in ipairs(SECTIONS) do table.insert(names, section.name) end
  root:fields(config, names)

  local plan = {}
  for _, section in ipairs(SECTIONS) do
    plan[section.name] = section.module.compile(config[section.name], root:at(section.name))
  end

  if #root.problems > 0 then return nil, root.problems end
  return plan, root.problems
end

-- source は config.lua のパス、または設定テーブル。
-- 成功時は Plan と空の一覧を、失敗時は nil と問題の一覧を返す。
function M.load(source)
  if type(source) ~= "string" then return M.compile(source) end

  local chunk, loadError = loadfile(source)
  if not chunk then return nil, { "config.lua を読み込めません: " .. tostring(loadError) } end

  local ok, result = pcall(chunk)
  if not ok then return nil, { "config.lua の実行中にエラーが起きました: " .. tostring(result) } end
  return M.compile(result)
end

return M
