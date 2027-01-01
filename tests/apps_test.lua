local test = require("tests.test_helper")
local fakeHs = require("tests.support.fake_hs")

local function load()
  local hs, state = fakeHs.install()
  return require("modules.apps"), state, hs
end

local function terminal(options)
  options = options or {}
  options.path = "/System/Applications/Utilities/Terminal.app"
  return fakeHs.app("ターミナル", options)
end

local function vscode()
  return fakeHs.app("Code", { path = "/Applications/Visual Studio Code.app" })
end

test.test("apps は表示名とファイル名のどちらでも、大文字小文字を区別せずに起動中のアプリを見つける", function()
  local apps, state = load()
  state.applications.terminal, state.applications.code = terminal(), vscode()

  test.equal(state.applications.terminal, apps.findRunning("Terminal"))
  test.equal(state.applications.terminal, apps.findRunning("ターミナル"))
  test.equal(state.applications.code, apps.findRunning("Visual Studio Code"))
  test.equal(state.applications.code, apps.findRunning("code"))
end)

test.test("apps は名前の一部が同じだけのアプリや、起動していないアプリを返さない", function()
  local apps, state = load()
  state.applications.xcode = fakeHs.app("Xcode")
  state.applications.helper = fakeHs.app("Google Chrome Helper")

  test.equal(nil, apps.findRunning("Code"))
  test.equal(nil, apps.findRunning("Google Chrome"))
  test.equal(nil, apps.findRunning("Zed"))
end)

test.test("apps は同じ名前なら Dock に出るアプリを優先する", function()
  local apps, _, hs = load()
  local background, main = fakeHs.app("Zed", { kind = 0 }), fakeHs.app("Zed")
  local running = { background, main }
  hs.application.runningApplications = function() return running end

  test.equal(main, apps.findRunning("Zed"))
  running = { main, background }
  test.equal(main, apps.findRunning("Zed"))
  running = { background }
  test.equal(background, apps.findRunning("Zed"))
end)

test.test("apps は最前面のアプリなら起動中の一覧を調べずに返す", function()
  local apps, state, hs = load()
  local zed = fakeHs.app("Zed")
  state.frontmostApplication = zed
  hs.application.runningApplications = function() error("一覧を調べない") end

  test.equal(zed, apps.findRunning("Zed"))
end)

test.test("apps はアプリを指すキーを表示名、ファイル名の順に返す", function()
  local apps = load()

  local keys = apps.keysOf(vscode())
  test.equal(2, #keys)
  test.equal("code", keys[1])
  test.equal("visual studio code", keys[2])

  keys = apps.keysOf(fakeHs.app("Zed"))
  test.equal(1, #keys, "表示名とファイル名が同じなら1つ")
  test.equal("zed", keys[1])

  local terminated = fakeHs.app("Zed")
  function terminated:path() return nil end
  test.equal(1, #apps.keysOf(terminated))
  test.equal(0, #apps.keysOf(nil))
end)

test.test("apps は最前面かどうかを pid で比べ、アプリには問い合わせない", function()
  local apps, state = load()
  local zed = fakeHs.app("Zed")
  function zed:isFrontmost() error("AX で最前面かを問い合わせない") end

  state.frontmostApplication = fakeHs.app("Zed", { pid = zed:pid() })
  test.equal(true, apps.isFrontmost(zed))
  state.frontmostApplication = fakeHs.app("Zed")
  test.equal(false, apps.isFrontmost(zed))
  state.frontmostApplication = nil
  test.equal(false, apps.isFrontmost(zed))
end)

test.test("apps はバンドルを持たないプロセスが混ざっていても、例外を出さずに探す", function()
  local apps, state = load()
  state.applications.daemon = fakeHs.app("daemon", { bundle = false, kind = -1 })
  state.applications.tool = fakeHs.app("tool", { bundle = false })
  state.applications.terminal = terminal()

  test.equal(state.applications.terminal, apps.findRunning("Terminal"))
  test.equal(state.applications.tool, apps.findRunning("tool"), "名前では見つけられる")
  test.equal(nil, apps.findRunning("Zed"))
end)

test.test("apps は画面を持てないプロセスを対象にしない", function()
  local apps, state = load()
  state.applications.agent = fakeHs.app("Zed", { kind = -1 })

  test.equal(nil, apps.findRunning("Zed"))
end)

test.test("apps はバンドルを持たないアプリのパスを nil とし、キーは表示名だけにする", function()
  local apps = load()
  local tool = fakeHs.app("tool", { bundle = false })

  test.equal(nil, apps.path(tool))
  test.equal(1, #apps.keysOf(tool))
  test.equal("tool", apps.keysOf(tool)[1])
  test.equal("/Applications/Zed.app", apps.path(fakeHs.app("Zed")))
end)
