-- Finder Cut。Finder で ⌘X → ⌘V の順に押すと、ファイルを移動する。
-- Finder はファイルの切り取りを持たないため、切り取りはコピーとして行う。
-- そのコピーが pasteboard に残っている間だけ、次の貼り付けを移動（⌥⌘V）に変える。
local ax = require("modules.ax")

local M = {}

local FINDER_BUNDLE_ID = "com.apple.finder"
-- 名前の変更中や検索欄では、文字の切り取り・貼り付けに任せる。
local TEXT_ROLES = { AXTextField = true, AXTextArea = true, AXComboBox = true }
-- コピーが pasteboard に反映されるのを待つ間隔（秒）と回数。最長で 1 秒待つ。
local COPY_POLL_SECONDS = 0.02
local COPY_POLL_LIMIT = 50

local cutChangeCount -- 切り取りでコピーした直後の pasteboard の changeCount。
local copyPoll

-- Finder でファイルを扱っているか。文字の編集中と AX の失敗時は偽を返し、通常の操作に任せる。
local function isHandlingFiles(app)
  if not app or app:bundleID() ~= FINDER_BUNDLE_ID then return false end
  local element = ax.application(app)
  local focused = element and ax.child(element, "AXFocusedUIElement")
  if not focused then return false end
  local role = focused:attributeValue("AXRole")
  return role ~= nil and not TEXT_ROLES[role]
end

-- 最前面アプリへ直接送る。全体へ送ると、自分の ⌘X / ⌘V の Hotkey に戻ってしまうため。
local function sendTo(app, mods, key)
  if app then hs.eventtap.keyStroke(mods, key, 0, app) end
end

local function stopCopyPoll()
  if copyPoll then copyPoll:stop() end
  copyPoll = nil
end

-- コピーは Finder が非同期に行うため、changeCount が変わるまで待って記録する。
local function rememberCopy(before)
  stopCopyPoll()
  local attempts = 0
  copyPoll = hs.timer.doEvery(COPY_POLL_SECONDS, function()
    attempts = attempts + 1
    local count = hs.pasteboard.changeCount()
    if count ~= before then
      cutChangeCount = count
    elseif attempts < COPY_POLL_LIMIT then
      return
    end
    stopCopyPoll()
  end)
end

function M.cut()
  local app = hs.application.frontmostApplication()
  if not isHandlingFiles(app) then return sendTo(app, { "cmd" }, "x") end

  cutChangeCount = nil
  rememberCopy(hs.pasteboard.changeCount())
  sendTo(app, { "cmd" }, "c")
end

function M.paste()
  local app = hs.application.frontmostApplication()
  -- 切り取りの後に別のものをコピーしていれば、通常の貼り付けにする。
  local hasCut = cutChangeCount ~= nil and cutChangeCount == hs.pasteboard.changeCount()
  if not (hasCut and isHandlingFiles(app)) then return sendTo(app, { "cmd" }, "v") end

  cutChangeCount = nil
  sendTo(app, { "cmd", "alt" }, "v")
end

return M
