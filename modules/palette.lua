-- Command Palette。登録済みの Hotkey と組み込みの Command を一覧し、選ぶと実行する。
-- 一覧は設定から作るため、Hotkey の早見表としても使える。
local commands = require("modules.commands")
local hotkeys = require("modules.hotkeys")
local timer = require("modules.timer")
local ui = require("modules.ui")

local M = {}

-- chooser を閉じて元のアプリへフォーカスが戻ってから実行する。
local RUN_DELAY_SECONDS = 0.05

local bound = {}
local actions = {} -- 表示中の行の動作。行には関数を持たせられないため、番号で引く。
local chooser
local pendingRun -- 実行前に timer が回収されないよう保持する。

-- hotkeys.start が返した、登録済みの Hotkey を受け取る。
function M.use(list)
  bound = list
end

local function buildRows()
  local rows = {}
  actions = {}
  local function add(text, subText, run)
    table.insert(actions, run)
    table.insert(rows, { text = text, subText = subText, action = #actions })
  end

  local boundCommands = {}
  for _, hotkey in ipairs(bound) do
    local commandId = hotkeys.commandId(hotkey)
    if commandId then boundCommands[commandId] = true end
    -- パレット自身は並べない。
    if commandId ~= "palette" then add(hotkey.label, hotkeys.describe(hotkey), hotkey.run) end
  end

  local remaining = timer.remainingText()
  if remaining then add("タイマーを停止", "残り " .. remaining, timer.cancel) end

  for _, command in ipairs(commands.all()) do
    if command.id ~= "palette" and not boundCommands[command.id] then
      add(command.label, "Hotkey なし", command.run)
    end
  end
  return rows
end

local function show()
  if not chooser then
    -- 行を選んでも、Esc などで閉じても呼ばれる。
    chooser = ui.chooser(function(row)
      local run = row and actions[row.action]
      if run then pendingRun = hs.timer.doAfter(RUN_DELAY_SECONDS, run) end
    end, {
      width = 40,
      rows = 12,
      placeholder = "Hotkey と Command を検索",
      searchSubText = true,
    })
  end

  chooser:choices(buildRows())
  chooser:query("")
  chooser:show()
end

-- パレットを開く。開いていれば閉じる。
function M.toggle()
  if chooser and chooser:isVisible() then
    chooser:hide()
  else
    show()
  end
end

return M
