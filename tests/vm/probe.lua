-- VM の Hammerspoon がこのファイルを設定として読み、実際のキー入力で貼り付けの予約を試す。
local root, dir = os.getenv("PROBE_ROOT") .. "/", os.getenv("PROBE_DIR") .. "/"
package.path = root .. "?.lua;" .. package.path
local result = assert(io.open(dir .. "result", "w"))
local function report(...) result:write(table.concat({ ... }, " "), "\n"):flush() end

local toasts = {}
local ui = require("modules.ui")
local toast = ui.toast
ui.toast = function(message, ...)
  table.insert(toasts, message)
  return toast(message, ...)
end
local taps, newTap = {}, hs.eventtap.new
hs.eventtap.new = function(...)
  local tap = newTap(...)
  table.insert(taps, tap)
  return tap
end
-- 置き換える ⌘V を送った直後に、続きを打つ。
local after
local keyStroke = hs.eventtap.keyStroke
hs.eventtap.keyStroke = function(mods, key, delay, app)
  keyStroke(mods, key, delay, app)
  if app and key == "v" and after then
    hs.eventtap.keyStrokes(after)
    after = nil
  end
end
local config = dofile(root .. "config.lua")
-- 共有の VM のキー配置と Dock には触れない。
config.remap, config.dockToggle = nil, false
assert(loadfile(root .. "init.lua"))(config)

local function wait(seconds) coroutine.yield(seconds) end
local function send(name, request)
  local file = assert(io.open(dir .. "request", "w"))
  file:write(hs.json.encode(request))
  file:close()
  os.rename(dir .. "request", dir .. name .. ".in")
end
local function read(name)
  local file = io.open(dir .. name .. ".out")
  local state = file and hs.json.decode(file:read("a"))
  if file then file:close() end
  return state or {}
end
local function waitUntil(seconds, fn)
  for _ = 1, seconds / 0.05 do
    if fn() then return true end
    wait(0.05)
  end
end
local function open(name, text, pos, length)
  send(name, { text = text, pos = pos, length = length or 0 })
  wait(0.2)
  assert(waitUntil(3, function()
    local state = read(name)
    return state.focus and state.text == text
  end), name .. " を準備できません " .. hs.json.encode(read(name)))
  wait(0.2)
end

-- text の | は段落の区切り、expected は「中」を持ち帰るか取り消した後の本文。
local flows = {
  { name = "持ち帰り", text = "前後", pos = 1, expected = "前中後" },
  { name = "追記してからの持ち帰り", text = "前後", pos = 1, typed = "ab", expected = "前中ab後" },
  { name = "空の入力欄への持ち帰り", text = "", pos = 0, expected = "中" },
  { name = "自分で戻って追記してからの持ち帰り", text = "前後", pos = 1, typed = "ab", back = "cd", expected = "前中abcd後" },
  { name = "貼り付けの直後に続けて打つ持ち帰り", text = "前後", pos = 1, after = "ab", expected = "前中ab後" },
  { name = "追記して消した後の持ち帰り", text = "前後", pos = 1, typed = "a", erase = true, expected = "前中後" },
  { name = "文字を選択してからの持ち帰り", text = "前素材後", pos = 1, length = 2, expected = "前中素材後" },
  { name = "次の段落がある行末への持ち帰り", text = "前|後", pos = 1, expected = "前中|後" },
  { name = "空の段落への持ち帰り", text = "前||後", pos = 2, expected = "前|中|後" },
  { name = "取り消し", text = "前後", pos = 1, cancel = true, expected = "前後" },
  { name = "文字を選択してからの取り消し", text = "前素材後", pos = 1, length = 2, cancel = true, expected = "前素材後" },
  { name = "復帰を始める時点で予約先が0.5秒応答しない持ち帰り", text = "前後", pos = 1, stall = 0.5, expected = "前中後" },
  { name = "復帰を始める時点で予約先が0.5秒応答しない取り消し", text = "前後", pos = 1, stall = 0.5, cancel = true, expected = "前後" },
}

local function try(target, source, flow)
  toasts, after = {}, flow.after
  open(target, flow.text, flow.pos, flow.length)
  hs.eventtap.keyStroke({ "ctrl" }, "v", 8000)
  if not waitUntil(2, function() return (read(target).text or ""):find("📍", 1, true) end) then return "📍 が入らない" end
  wait(0.1)
  if flow.typed then
    hs.eventtap.keyStrokes(flow.typed)
    wait(0.2)
  end
  if flow.erase then
    hs.eventtap.keyStroke({}, "delete", 8000)
    wait(0.2)
  end
  open(source, "中", 0, 1)
  if flow.back then
    send(target, { activate = true })
    if not waitUntil(2, function() return read(target).focus end) then return "予約先に戻れない" end
    wait(0.2)
    hs.eventtap.keyStrokes(flow.back)
    wait(0.2)
    open(source, "中", 0, 1)
  end
  if flow.stall then
    send(target, { stall = flow.stall })
    wait(0.1)
  end
  if flow.cancel then
    hs.eventtap.keyStroke({ "ctrl" }, "v", 8000)
  else
    hs.eventtap.keyStroke({ "cmd" }, "c", 8000)
  end
  waitUntil(3, function() return read(target).text == flow.expected end)
  -- 二重に貼り付けないことも確かめる。
  wait(0.3)
  local state = read(target)
  if state.text ~= flow.expected then return "本文「" .. tostring(state.text) .. "」" end
  if not state.focus then return "予約先に戻っていない" end
  -- 予約中だけの入力監視が、終わった後も残らないことを確かめる。
  if not waitUntil(1, function()
    for _, tap in ipairs(taps) do if tap:isEnabled() then return false end end
    return true
  end) then return "入力の監視が止まらない" end
end

local failures = 0
local function run()
  report("Hammerspoon " .. hs.processInfo.version, "アクセシビリティ " .. tostring(hs.accessibilityState()))
  wait(1)
  for _, pair in ipairs({ { "native", "web" }, { "web", "native" } }) do
    for _, flow in ipairs(flows) do
      -- native は段落を分けない。
      if pair[1] == "web" or not flow.text:find("|", 1, true) then
        local problem = try(pair[1], pair[2], flow)
        if problem then failures = failures + 1 end
        report((problem and "not ok - " or "ok - ") .. pair[1], flow.name,
          problem and "→ " .. problem .. "、表示「" .. table.concat(toasts, " / ") .. "」" or "")
        wait(0.2)
      end
    end
  end
end

local co = coroutine.create(run)
local function step()
  local ok, delay = coroutine.resume(co)
  if ok and delay then
    _G.probeTimer = hs.timer.doAfter(delay, step)
    return
  end
  if not ok then
    failures = failures + 1
    report("中断", debug.traceback(co, delay))
  end
  report(failures .. " failures")
  result:close()
  assert(io.open(dir .. "done", "w")):write(failures):close()
end
step()
