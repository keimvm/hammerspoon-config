-- scripts/eval が用意した一時ディレクトリ内で、各ケースを独立して実行する。
local dir, checks, scenarios = nil, 0, {}

local function read(path)
  local file = assert(io.open(dir .. "/" .. path))
  local text = assert(file:read("a"))
  assert(file:close())
  return text
end

local function write(path, text)
  local file = assert(io.open(dir .. "/" .. path, "w"))
  assert(file:write(text))
  assert(file:close())
end

-- 変異の挿入に失敗したケースは、対象のツールが検出したことにしない。
local function replace(path, from, to)
  local text = read(path)
  local first, last = text:find(from, 1, true)
  assert(first and not text:find(from, last + 1, true), path .. " の再現箇所を特定できません")
  write(path, text:sub(1, first - 1) .. to .. text:sub(last + 1))
end

-- 後から直した箇所を壊す。直す前の版（original がある版）では、そのままの形を評価する。
local function regress(path, fixed, broken, original)
  local text = read(path)
  if text:find(fixed, 1, true) then return replace(path, fixed, broken) end
  assert(text:find(original, 1, true), path .. " の再現箇所を特定できません")
end

local function command(cmd)
  local pipe = assert(io.popen("cd " .. dir .. " && (" .. cmd .. ") 2>&1"))
  local output = pipe:read("a")
  local ok, why, code = pipe:close()
  assert(why == "exit", cmd .. " が中断されました")
  return output, ok and 0 or code
end

local function run(cmd)
  local output, code = command(cmd)
  assert(code == 0, cmd .. " に失敗\n" .. output)
  return output
end

local worktree, staged = "./scripts/check", "./scripts/check --staged"

local function check(cmd, expectSuccess, ...)
  local status = "git ls-files --stage && git diff --cached --binary && git status --short"
  local before = run(status)
  checks = checks + 1
  local copy = "../before" .. checks
  run("cp -R . " .. copy)
  local output, code = command(cmd)
  assert(run(status) == before, cmd .. " が Git の状態を変更しました")
  run("diff -qr -x .git . " .. copy)
  local function fail(reason)
    local details = output:gsub("\nok %- [^\n]*", ""):gsub("^ok %- [^\n]*\n", "")
    error(cmd .. " " .. reason .. " (exit " .. code .. ")\n" .. details, 0)
  end
  if (code == 0) ~= expectSuccess then fail("の成否が逆です") end
  if expectSuccess and not output:match("[1-9]%d* tests, 0 failures") then fail("でテストが完走していません") end
  for _, fragment in ipairs({ ... }) do
    if not output:find(fragment, 1, true) then fail("で「" .. fragment .. "」を確認できません") end
  end
  return output
end

local function scenario(id, name, fn) table.insert(scenarios, { id = id, name = name, fn = fn }) end

scenario("clean", "正常な作業ツリーとステージの両方を受け入れる", function()
  local output = check(worktree, true)
  assert(not output:find("未 push", 1, true), "ほかの変更がないのに、未 push の変更を知らせました")
  check(staged, true)
end)

local function addHotkey()
  local f5 = '{ "f5", send = "cmd+r", once = true },'
  replace("config.lua", f5, '{ "ctrl+alt+q", app = "Example" },\n    ' .. f5)
end

scenario("hotkeys", "Hotkey の追加で登録件数と F5 の位置が変わっても通る", function()
  addHotkey()
  check(worktree, true)
end)

scenario("missing", "実際に登録を1件落とすと起動テストが失敗する", function()
  local start = "local bound, failures = hotkeys.start(plan.hotkeys)"
  replace("init.lua", start, "table.remove(plan.hotkeys)\n" .. start)
  check(worktree, false, "not ok - init.lua は同梱の設定を検証して各機能を開始する")
end)

scenario("local", "手元だけの割り当てを前提にしたテストをコミット前に検出する", function()
  addHotkey()
  write("tests/local_test.lua", [[
local test = require("tests.test_helper")
test.test("local-only binding", function()
  for _, entry in ipairs(dofile("config.lua").hotkeys) do
    if entry.app == "Example" then return end
  end
  error("local-only binding missing")
end)
]])
  run("git add tests/local_test.lua")
  check(worktree, true)
  check(staged, false, "not ok - local-only binding", "local-only binding missing")
end)

scenario("typo", "設定ミスの場所を示し、正常なステージには持ち込まない", function()
  replace("config.lua", 'app = "Typora"', 'app = "Typora", onyl = "Example"')
  check(worktree, false, ".onyl", "only")
  check(staged, true)
end)

scenario("untracked", "未追跡モジュールとテストの失敗を一度で両方報告する", function()
  write("modules/extra.lua", "return {}\n")
  write("tests/extra_test.lua", [[
require("tests.test_helper").test("extra", function() error("extra failure") end)
]])
  check(worktree, false, "modules/extra.lua", "extra failure")
end)

scenario("intent", "git add -N だけでは追加漏れの検査を通さない", function()
  write("modules/extra.lua", "return {}\n")
  run("git add -N modules/extra.lua")
  check(worktree, false, "modules/extra.lua")
end)

scenario("dependency", "ステージにない依存を手元のファイルで補わない", function()
  write("modules/extra.lua", "return {}\n")
  write("init.lua", 'require("modules.extra")\n' .. read("init.lua"))
  run("git add init.lua && git add -N modules/extra.lua")
  check(staged, false, "modules.extra")
end)

scenario("whitespace", "手元で直してもステージに残った行末空白を検出する", function()
  local clean = read("README.md") .. "\nExample\n"
  write("README.md", clean:gsub("Example\n$", "Example  \n"))
  run("git add README.md")
  write("README.md", clean)
  check(staged, false, "README.md")
end)

scenario("ipc", "計測用の hs.ipc が残ったら起動時に原因を一度だけ示す", function()
  write("init.lua", 'require("hs.ipc")\n' .. read("init.lua"))
  local output = check(worktree, false, "init.lua", "hs.ipc")
  local _, count = output:gsub("module 'hs%.ipc' not found", "")
  assert(count == 1, "同じ読み込みエラーが " .. count .. " 回出ました")
end)

scenario("modifier", "Option を離す前にコピーする退行をテストで検出する", function()
  replace("modules/fetch.lua", "mods.ctrl or mods.alt or mods.shift", "mods.ctrl or mods.shift")
  check(worktree, false, "not ok - 持ち帰るキーを変更しても修飾キーを離した後にだけコピーし", "alt を押したままコピーしない")
end)

scenario("typing", "ピンの後ろへの追記を拒否する旧挙動をテストで検出する", function()
  replace("modules/fetch.lua", "current < t.markedLength", "current ~= t.markedLength")
  check(worktree, false, "not ok - ピンの直後に書き足してから")
end)

scenario("fn", "コピーの送信前に押された fn を無視する退行を検出する", function()
  replace("modules/fetch.lua", "mods.shift or mods.fn then return end", "mods.shift then return end")
  check(worktree, false, "not ok - 持ち帰り開始後に fn を押し続けると")
end)

scenario("switcher", "単一ウィンドウを隠す前の AX 問い合わせを検出する", function()
  replace("modules/app_switcher.lua", "local frontmost = apps.isFrontmost(app)", "local frontmost = app:isFrontmost()")
  check(worktree, false, "not ok - App Switcher", "AX で最前面かを問い合わせない")
end)

scenario("stale", "持ち帰りで AX の応答遅れを入力欄の消失とみなす条件が残っていたら検出する", function()
  regress("modules/fetch.lua", "  if valid == false then return finish(t, LOST) end\n  if not t.returning", "  if not valid then return finish(t, LOST) end\n  if not t.returning", "if not available(t) then return finish(t, LOST) end")
  check(worktree, false, "not ok - 持ち帰りは AX の応答が途切れても")
end)

scenario("selection", "選択範囲を一度読めないだけで、貼り付け後に元のテキストが残る退行を検出する", function()
  regress("modules/fetch.lua", '  if hashErr == "Messaging failed" then\n', "  if false then\n", "t.originalHash = selectionHash(view.field, view.original)")
  check(worktree, false, "not ok - 選択範囲への持ち帰りは AX の応答が途切れても")
end)

scenario("paragraph", "置換の直前に段落を一度確かめられないだけで中止する退行を検出する", function()
  replace("modules/fetch.lua", "if not validParagraph(t) then return end\n  local text", "if not validParagraph(t) then return finish(t, LOST) end\n  local text")
  check(worktree, false, "not ok - 段落単位の入力欄でも、持ち帰りは AX の応答が途切れても")
end)

scenario("trailing", "作業ツリーの行末空白を、別のコマンドに頼らず検出する", function()
  write("README.md", read("README.md") .. "\nExample  \n")
  check(worktree, false, "README.md", "trailing whitespace")
end)

scenario("lua", "Lua がなければ用意する方法を示し、用意した後は PATH を変えずに検証できる", function()
  local bin = run("dirname \"$(command -v lua)\""):gsub("\n", "")
  local env = "XDG_CACHE_HOME=\"$PWD/../cache\" PATH=/usr/bin:/bin "
  check(env .. worktree, false, "scripts/setup-lua")
  run("mkdir -p ../cache/hammerspoon-config/lua-5.4 && ln -s '" .. bin .. "' ../cache/hammerspoon-config/lua-5.4/bin")
  check(env .. worktree, true)
end)

scenario("unpushed", "別ブランチにだけある変更を知らせ、push された後は知らせない", function()
  run("git init -q --bare ../origin && git remote add origin ../origin && git push -q origin HEAD:refs/heads/main")
  write("modules/fetch.lua", read("modules/fetch.lua") .. "-- example\n")
  run("git checkout -qb parallel && git -c user.name=Eval -c user.email=eval@example.invalid commit -qam parallel-change && git checkout -q -")
  local id = run("git rev-parse --short parallel"):gsub("\n", "")
  check(worktree, true, id .. " parallel parallel-change")
  check(staged, true, id .. " parallel parallel-change")
  write("config.lua", "broken")
  check(worktree, false, id .. " parallel parallel-change")
  run("git checkout -q config.lua")
  run("git push -q origin parallel")
  assert(not check(worktree, true):find(id, 1, true), "push 済みの変更を未 push と知らせました")
end)

local function runCase(case)
  dir = case.id .. "/repo"
  assert(os.execute("mkdir " .. case.id .. " && cp -R base " .. dir))
  local ok, err = pcall(case.fn)
  print((ok and "ok" or "not ok") .. " - " .. case.id .. "  " .. case.name)
  if not ok then print(err) end
  return ok
end

local passed, total = 0, 0
if arg[1] then
  for _, case in ipairs(scenarios) do
    if case.id == arg[1] then
      total = 1
      if runCase(case) then passed = 1 end
    end
  end
else
  -- ケースは別々のリポジトリで動くので、8件ずつ並行して実行する。
  total = #scenarios
  for first = 1, total, 8 do
    local pipes = {}
    for i = first, math.min(first + 7, total) do
      table.insert(pipes, assert(io.popen("lua -E '" .. arg[0] .. "' " .. scenarios[i].id .. " 2>&1")))
    end
    for _, pipe in ipairs(pipes) do
      io.write((pipe:read("a"):gsub("%d+/%d+ passed\n$", "")))
      if pipe:close() then passed = passed + 1 end
    end
  end
end

if total == 0 then
  io.stderr:write("該当する評価ケースがありません\n")
  os.exit(2)
end
print(string.format("%d/%d passed", passed, total))
if passed < total then os.exit(1) end
