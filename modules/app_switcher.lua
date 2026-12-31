-- App Switcher。アプリを起動、フォーカス、非表示、またはウィンドウを順に切り替える。
-- 分岐は実機で見つかった問題への対応を積み重ねたもの。経緯は docs/design.md を参照。
local apps = require("modules.apps")
local ui = require("modules.ui")

local M = {}

local log = hs.logger.new("app_switcher", "warning")
-- 最前面で2回押したとみなす間隔（秒）。この間は非表示を保留する。
local DOUBLE_PRESS_SECONDS = 0.3
-- 新しいウィンドウを開くよう求めてから、それを前面に出すまでの待ち時間（秒）。
local REOPEN_FOCUS_DELAY_SECONDS = 0.05

-- 最前面で押した直後の状態。{ key, at, app, hideTimer, windowId }
-- hideTimer は保留中の非表示、windowId は巡回で直前に進めた先。
local lastPress

-- 保留中の非表示を取り消す。別アプリの Hotkey なら、取り消さずにすぐ隠す。
local function settlePendingHide(key)
  local pending = lastPress
  lastPress = nil
  if not (pending and pending.hideTimer) then return end

  pending.hideTimer:stop()
  if pending.key ~= key then apps.hide(pending.app) end
end

-- 候補は { window, id } の一覧。アプリのウィンドウ一覧の順（重なり順）に並べる。
-- OS を跨ぐ ID の取得は候補ごとに1回とし、以降は Lua の値だけを比べる。
local function candidatesOf(app)
  local candidates, seen = {}, {}
  local function add(window)
    if not window then return end
    local id = window:id()
    if not id or id <= 0 or seen[id] then return end
    -- 標準の window filter と同じ種類だけを扱い、補助パネルや Finder のデスクトップを除く。
    -- タイトルのないダイアログも除く。Zed の小さな浮動ウィンドウなどが2枚目に数えられ、隠すのが遅れるため。
    local subrole = window:subrole()
    if not hs.window.filter.allowedWindowRoles[subrole] then return end
    if subrole ~= "AXStandardWindow" and (window:title() or "") == "" then return end
    seen[id] = true
    table.insert(candidates, { window = window, id = id })
  end

  for _, window in ipairs(app:allWindows() or {}) do add(window) end
  -- 別 Space のウィンドウが一覧から取れないアプリでも、新規表示を求める前に確かめる。
  if #candidates == 0 then
    add(app:mainWindow())
    add(app:focusedWindow())
  end
  return candidates
end

-- 各ディスプレイで表示中の Space にある候補を優先する。なければ別 Space の候補を返す。
-- 戻り値は候補と、それが表示中の Space のものかどうか。
-- Space を確かめられなければ nil を返す。取得の失敗を「ウィンドウがない」と取り違えて別の Space へ移動しないため。
local function preferCurrentSpace(candidates)
  if #candidates == 0 then return candidates, false end

  local ok, activeSpaces, err = pcall(hs.spaces.activeSpaces)
  if not ok or not activeSpaces or next(activeSpaces) == nil then
    log.wf("active space lookup failed: %s", err or activeSpaces or "unknown error")
    return nil
  end
  local isActive = {}
  for _, spaceId in pairs(activeSpaces) do isActive[spaceId] = true end

  local current, other, lookupFailed = {}, {}, false
  for _, candidate in ipairs(candidates) do
    local spacesOk, spaces, spacesErr = pcall(hs.spaces.windowSpaces, candidate.window)
    if not spacesOk or not spaces then
      log.wf("window space lookup failed for %s: %s", tostring(candidate.id), spacesErr or spaces or "unknown error")
      lookupFailed = true
    elseif #spaces > 0 then
      local inCurrent = false
      for _, spaceId in ipairs(spaces) do
        if isActive[spaceId] then
          inCurrent = true
          break
        end
      end
      table.insert(inCurrent and current or other, candidate)
    end
    -- 所属が空の要素（非表示タブなど）は候補から外す。取得の失敗とは区別する。
  end

  -- 表示中の Space にあると確かめられた候補は、ほかの取得に失敗していても使える。
  if #current > 0 then return current, true end
  if lookupFailed or #other == 0 then return nil end
  return other, false
end

local function unminimized(candidates)
  local result = {}
  for _, candidate in ipairs(candidates) do
    if not candidate.window:isMinimized() then table.insert(result, candidate) end
  end
  return result
end

local function findById(candidates, id)
  if not id then return nil end
  for _, candidate in ipairs(candidates) do
    if candidate.id == id then return candidate end
  end
end

local function focusedWindowId(app)
  local window = app:focusedWindow()
  return window and window:id()
end

-- 戻り先。直前に使ったウィンドウ、なければ重なり順で一番上を選ぶ。
-- 最小化中のウィンドウは、ほかに候補がないときだけ選ぶ。
local function returnTarget(app, candidates)
  local visible = unminimized(candidates)
  local pool = #visible > 0 and visible or candidates
  return findById(pool, focusedWindowId(app)) or pool[1]
end

-- 巡回は重なり順ではなく ID 順にする。前面に出すたびに重なり順が変わるため。
local function nextInCycle(candidates, currentId)
  local sorted = { table.unpack(candidates) }
  table.sort(sorted, function(a, b) return a.id < b.id end)
  for index, candidate in ipairs(sorted) do
    if candidate.id == currentId then return sorted[index % #sorted + 1] end
  end
  return sorted[1]
end

local function focus(app, window)
  if window:isMinimized() then window:unminimize() end

  -- 再表示より先に対象を main にする。先に再表示すると、直前のウィンドウがある別の Space へ移動するため。
  -- focus() 自体がアプリの前面化と Finder 対策を行う。
  window:becomeMain()
  app:unhide()
  window:focus()
  window:raise()
end

-- ウィンドウを開くようアプリに求め、開いたものを前面に出す。
local function reopen(app, name)
  local bundleID = app:bundleID()
  if bundleID then
    local ok, _, err = hs.osascript.applescript(string.format('tell application id "%s" to reopen', bundleID))
    if not ok then log.wf("reopen failed for %s: %s", bundleID, err or "unknown error") end
  end

  hs.timer.doAfter(REOPEN_FOCUS_DELAY_SECONDS, function()
    local running = apps.findRunning(name)
    if not running then return end

    local candidates = preferCurrentSpace(candidatesOf(running))
    if candidates and #candidates > 0 then
      focus(running, returnTarget(running, candidates).window)
    end
  end)
end

-- 画面上にある、そのアプリの通常レベルのウィンドウの数。WindowServer の情報だけを使い、アプリには問い合わせない。
-- 最小化中や別 Space のウィンドウ、浮動パネルは数えない。取得できなければ nil。
local function onscreenWindowCount(app)
  local ok, list = pcall(hs.window.list, true)
  if not ok or type(list) ~= "table" then return nil end

  local pid, count = app:pid(), 0
  for _, info in ipairs(list) do
    if info.kCGWindowOwnerPID == pid and info.kCGWindowLayer == 0 and (info.kCGWindowAlpha or 1) > 0 then
      count = count + 1
    end
  end
  return count
end

-- 最前面で押されたとき。1回なら隠し、短い間隔で続けて押されたら次のウィンドウへ進む。
-- visible は表示中の Space にある最小化していない候補。1つなら巡回先がないため、待たずに隠す。
local function pressWhileFrontmost(app, key, visible, focusedId)
  local now = hs.timer.secondsSinceEpoch()
  local previous = lastPress
  local isRepeat = previous and previous.key == key and now - previous.at < DOUBLE_PRESS_SECONDS
  settlePendingHide(key)

  if #visible < 2 then
    apps.hide(app)
    return
  end

  if isRepeat then
    -- 前面化の直後は focusedWindow が古いことがあるため、直前に進めた先を基準にする。
    local target = nextInCycle(visible, previous.windowId or focusedId)
    lastPress = { key = key, at = now, windowId = target.id }
    focus(app, target.window)
    return
  end

  local pending = { key = key, at = now, app = app }
  pending.hideTimer = hs.timer.doAfter(DOUBLE_PRESS_SECONDS, function()
    if lastPress == pending then lastPress = nil end
    apps.hide(app)
  end)
  lastPress = pending
end

-- name は App Name。状況の判定を先に済ませ、保留中の非表示は動作の直前に片づける。
function M.toggleOrCycle(name)
  local app = apps.findRunning(name)
  local key = (app and app:bundleID()) or name

  if not app then
    settlePendingHide(key)
    if not hs.application.launchOrFocus(name) then
      ui.toast(name .. " を起動できません。app に書いたアプリ名を確認してください。", 2)
    end
    return
  end

  -- 画面上のウィンドウが1つなら巡回先がないため、AX で調べずにすぐ隠す。
  -- Zed など、最前面の間は AX の応答に 0.5 秒ほどかかるアプリがあるため。
  local frontmost = apps.isFrontmost(app)
  if frontmost and onscreenWindowCount(app) == 1 then
    settlePendingHide(key)
    apps.hide(app)
    return
  end

  local candidates = candidatesOf(app)
  if #candidates == 0 then
    settlePendingHide(key)
    reopen(app, name)
    return
  end

  local preferred, inCurrentSpace = preferCurrentSpace(candidates)
  if not preferred then
    settlePendingHide(key)
    ui.toast("デスクトップを確認できませんでした。もう一度押してください。", 2)
    return
  end

  -- 表示中の Space のウィンドウを使っているときだけ、隠すか巡回する。
  -- Finder のデスクトップが最前面なだけなら、隠さずに別 Space のウィンドウを開く。
  if frontmost and inCurrentSpace then
    local visible = unminimized(preferred)
    local focusedId = focusedWindowId(app)
    if findById(visible, focusedId) then
      pressWhileFrontmost(app, key, visible, focusedId)
      return
    end
  end

  settlePendingHide(key)
  focus(app, returnTarget(app, preferred).window)
end

-- 持ち帰るときは候補を選び直さず、予約したウィンドウにだけ戻る。
function M.returnTo(app, window)
  settlePendingHide(app:bundleID() or app:name())
  focus(app, window)
end

return M
