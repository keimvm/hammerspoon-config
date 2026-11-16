-- Timer。同時に1本だけの one-shot countdown。残り時間はメニューバーに表示する。
local ui = require("modules.ui")

local M = {}

-- seconds は1単位の秒数、other は Tab で切り替える先。
local UNITS = {
  minutes = { label = "分", min = 1, max = 180, seconds = 60, other = "seconds" },
  seconds = { label = "秒", min = 1, max = 10800, seconds = 1, other = "minutes" },
}
local UNIT_LETTERS = { s = "seconds", m = "minutes" }
local DEFAULT_UNIT = "minutes"
local COMPLETION_SOUND_NAME = "Tink"
local COMPLETION_SOUND_VOLUME = 0.25

local chooser
local unitToggle -- 入力画面を開いている間だけ有効にする Tab の Hotkey。
local unit = DEFAULT_UNIT
local running -- 実行中の countdown。{ amount, unit, endsAt, menubar, timer }
local completionSound

-- 入力欄の s / m を単位の切り替えとして取り除き、残りを数値として読む。
-- 戻り値は s / m を除いた入力、単位、chooser に出す行（空欄なら nil）。
-- 開始できる行だけが seconds を持ち、それ以外の行は入力の案内。
local function parseQuery(query, currentUnit)
  local unitName = currentUnit
  local digits = query:gsub("[sSmM]", function(letter)
    unitName = UNIT_LETTERS[string.lower(letter)]
    return ""
  end)

  local row
  if digits:find("%D") then
    row = { text = "数字と s / m だけ入力してください" }
  elseif digits ~= "" then
    local spec = UNITS[unitName]
    local amount = tonumber(digits)
    if amount >= spec.min and amount <= spec.max then
      row = {
        text = string.format("%d%sで開始", amount, spec.label),
        amount = amount,
        unit = unitName,
        seconds = amount * spec.seconds,
      }
    else
      row = { text = string.format("%d〜%d%sで入力してください", spec.min, spec.max, spec.label) }
    end
  end
  return digits, unitName, row
end

local function formatRemaining(seconds)
  local whole = math.ceil(seconds)
  return string.format("%d:%02d", whole // 60, whole % 60)
end

local function remainingSeconds()
  return running.endsAt - hs.timer.secondsSinceEpoch()
end

local function playCompletionSound()
  if not completionSound then
    completionSound = hs.sound.getByName(COMPLETION_SOUND_NAME)
    if completionSound then completionSound:volume(COMPLETION_SOUND_VOLUME) end
  end
  if completionSound then completionSound:play() end
end

local function stop()
  if not running then return end
  running.timer:stop()
  if running.menubar then running.menubar:delete() end
  running = nil
end

local function complete()
  local text = string.format("%d%sが経過しました", running.amount, UNITS[running.unit].label)
  stop()
  ui.sticky(text)
  playCompletionSound()
end

-- 残り時間は壁時計から求める。スリープなどで tick が遅れても、期限はずれない。
local function tick()
  if not running then return end
  local remaining = remainingSeconds()
  if remaining <= 0 then
    complete()
  elseif running.menubar then
    running.menubar:setTitle(formatRemaining(remaining))
  end
end

local function start(row)
  stop()

  local menubar = hs.menubar.new()
  if menubar then
    menubar:setTitle(formatRemaining(row.seconds))
    menubar:setMenu(function()
      return { { title = "キャンセル", fn = stop } }
    end)
  end

  running = {
    amount = row.amount,
    unit = row.unit,
    endsAt = hs.timer.secondsSinceEpoch() + row.seconds,
    menubar = menubar,
    timer = hs.timer.doEvery(1, tick),
  }
end

local function applyQuery(query)
  local digits, row
  digits, unit, row = parseQuery(query, unit)
  if digits ~= query then chooser:query(digits) end

  local spec = UNITS[unit]
  chooser:placeholderText(string.format("%s（%d〜%d）", spec.label, spec.min, spec.max))
  chooser:choices(row and { row } or {})
end

local function ensureChooser()
  if chooser then return end

  -- 行を選んでも、Esc などで閉じても呼ばれる。
  chooser = ui.chooser(function(row)
    unitToggle:disable()
    if row and row.seconds then start(row) end
  end)
  chooser:queryChangedCallback(function(query) applyQuery(query or "") end)

  -- Tab は数値を保ったまま単位を切り替える。
  unitToggle = hs.hotkey.new({}, "tab", function()
    -- 入力画面が閉じているのに有効なままだと Tab キーが使えなくなるため、必ず無効に戻す。
    if not chooser:isVisible() then
      unitToggle:disable()
      return
    end
    unit = UNITS[unit].other
    applyQuery(chooser:query() or "")
  end)
end

local function show()
  ensureChooser()
  unit = DEFAULT_UNIT
  chooser:query("")
  applyQuery("")
  chooser:show()
  unitToggle:enable()
end

local function hide()
  chooser:hide()
  unitToggle:disable()
end

-- 入力画面を開く。開いていれば閉じる。実行中の countdown は続く。
function M.toggle()
  if chooser and chooser:isVisible() then
    hide()
  else
    show()
  end
end

-- 実行中なら残り時間（例: 12:34）を返す。
function M.remainingText()
  if not running then return nil end
  return formatRemaining(math.max(remainingSeconds(), 0))
end

function M.cancel()
  stop()
end

return M
