-- アプリの照合と操作。App Name で起動中のアプリを見分け、最前面の判定と非表示を行う。
-- どれもアプリには問い合わせない（AX を使わない）ため、応答の遅いアプリでも待たされない。
local M = {}

local log = hs.logger.new("apps", "warning")

-- App Name の照合に使うキー。大文字小文字は区別しない。
function M.key(name)
  return string.lower(name)
end

-- アプリのバンドルのパス。バンドルを持たないプロセスや、終了したアプリでは nil。
-- app:path() は、バンドルを持たないプロセスに呼ぶと例外を投げる（Hammerspoon 1.1.1）。
-- bundle ID のないプロセスには呼ばず、bundle ID があっても例外になるプロセスが実機にあるため pcall でも受ける。
function M.path(app)
  if not app:bundleID() then return nil end
  local ok, path = pcall(app.path, app)
  return ok and path or nil
end

-- アプリのファイル名から .app を除いたもの（例: Visual Studio Code）。
local function fileName(app)
  local path = M.path(app)
  return path and path:match("([^/]+)%.app/*$")
end

-- app を指す App Name のキーの一覧。表示名（メニューバーに出る名前）と、ファイル名の2つ。
-- macOS 付属のアプリは表示名が日本語になり（Terminal は「ターミナル」）、
-- Visual Studio Code（表示名は Code）のように両者が違うアプリもあるため、どちらでも指せるようにする。
function M.keysOf(app)
  local keys = {}
  if not app then return keys end

  local name = app:name()
  if name then table.insert(keys, M.key(name)) end
  local file = fileName(app)
  if file and M.key(file) ~= keys[1] then table.insert(keys, M.key(file)) end
  return keys
end

local function isNamed(app, key)
  local name = app:name()
  if name and M.key(name) == key then return true end
  local file = fileName(app)
  return file ~= nil and M.key(file) == key
end

-- App Name が指す起動中のアプリを返す。Dock に出るアプリを優先する。
-- hs.application.get / find は使わない。名前の部分一致とウィンドウのタイトルでも探すため、
-- 起動していないアプリを探すと別のアプリを返すことがあり、全アプリのウィンドウを AX で調べるので遅い。
function M.findRunning(name)
  local key = M.key(name)
  -- 隠す・巡回するときは最前面にあるため、一覧を調べる前に確かめる。
  local front = hs.application.frontmostApplication()
  if front and isNamed(front, key) then return front end

  -- kind は Dock に出るアプリが 1、出ないアプリが 0、画面を持てないプロセスが -1。
  local notInDock
  for _, app in ipairs(hs.application.runningApplications()) do
    local kind = app:kind()
    if kind >= 0 and isNamed(app, key) then
      if kind == 1 then return app end
      notInDock = notInDock or app
    end
  end
  return notInDock
end

-- app:isFrontmost() は AX でアプリに問い合わせるため、最前面の Zed などで 0.4 秒ほど待たされる。
-- NSWorkspace の最前面アプリと pid で比べる。
function M.isFrontmost(app)
  local front = hs.application.frontmostApplication()
  return front ~= nil and front:pid() == app:pid()
end

-- app:hide() は AX でアプリに隠すよう求め、結果も AX で読み返す。最前面の Zed などはこの応答に
-- 0.4 秒ほどかかるため、AppleScriptObjC から NSRunningApplication で隠す。失敗したときだけ app:hide() を使う。
-- AppKit を読み込むと1回 0.02 秒ほどかかるため、クラスは NSClassFromString で取る。
-- アプリが終了していればエラーになる。hide の戻り値は隠せた場合も false になるため使わない。
function M.hide(app)
  local ok = hs.osascript.applescript(string.format(
    'use framework "Foundation"\n'
      .. '((current application\'s NSClassFromString("NSRunningApplication"))'
      .. "'s runningApplicationWithProcessIdentifier:%d)'s hide()",
    app:pid()
  ))
  if ok then return end
  log.wf("hide via NSRunningApplication failed for %s", app:name())
  app:hide()
end

return M
