-- run で呼べる組み込みの Command。コマンドパレットにも、この順で並ぶ。
local finderCut = require("modules.finder_cut")
local remap = require("modules.remap")
local timer = require("modules.timer")

local M = {}

-- palette と reloader は、このモジュールを（hotkeys を通して）読み込む側にある。
-- 循環を避けるため、この2つだけは実行時に読み込む。どちらも init.lua が起動時に読み込んでいる。
local COMMANDS = {
  {
    id = "palette",
    label = "コマンドパレット",
    run = function() require("modules.palette").toggle() end,
  },
  {
    id = "timer",
    label = "タイマー",
    run = timer.toggle,
  },
  {
    id = "reload",
    label = "設定を再読み込み",
    run = function() require("modules.reloader").reload({ force = true }) end,
  },
  {
    id = "console",
    label = "Hammerspoon Console を開く",
    run = function() hs.openConsole() end,
  },
  {
    id = "finder-cut",
    label = "Finder でファイルを切り取り",
    run = finderCut.cut,
  },
  {
    id = "finder-paste",
    label = "Finder で貼り付け（切り取ったファイルは移動）",
    run = finderCut.paste,
  },
  {
    id = "remap-off",
    label = "キー変換を一時解除",
    run = remap.clear,
  },
}

local byId = {}
for _, command in ipairs(COMMANDS) do byId[command.id] = command end

function M.get(id)
  return byId[id]
end

function M.all()
  return COMMANDS
end

function M.ids()
  local ids = {}
  for _, command in ipairs(COMMANDS) do table.insert(ids, command.id) end
  return ids
end

return M
