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
-- unsolved の欄で起きる失敗は、直るまで結果に出すだけで不合格にしない。直ったら印を外す。
local flows = {
  { name = "持ち帰り", text = "前後", pos = 1, expected = "前中後" },
  { name = "追記してからの持ち帰り", text = "前後", pos = 1, typed = "ab", expected = "前中ab後" },
  { name = "空の入力欄への持ち帰り", text = "", pos = 0, expected = "中" },
  { name = "選択範囲への持ち帰り", text = "前素材後", pos = 1, length = 2, expected = "前中後", unsolved = "web" },
  { name = "次の段落がある行末への持ち帰り", text = "前|後", pos = 1, expected = "前中|後" },
  { name = "空の段落への持ち帰り", text = "前||後", pos = 2, expected = "前|中|後" },
  { name = "取り消し", text = "前後", pos = 1, cancel = true, expected = "前後" },
  { name = "選択範囲からの取り消し", text = "前素材後", pos = 1, length = 2, cancel = true, expected = "前素材後" },
  { name = "復帰を始める時点で予約先が0.5秒応答しない持ち帰り", text = "前後", pos = 1, stall = 0.5, expected = "前中後" },
  { name = "復帰を始める時点で予約先が0.5秒応答しない取り消し", text = "前後", pos = 1, stall = 0.5, cancel = true, expected = "前後" },
}

local function try(target, source, flow)
  toasts = {}
  open(target, flow.text, flow.pos, flow.length)
  hs.eventtap.keyStroke({ "ctrl" }, "v", 8000)
  if not waitUntil(2, function() return (read(target).text or ""):find("📍", 1, true) end) then return "📍 が入らない" end
  wait(0.1)
  if flow.typed then
    hs.eventtap.keyStrokes(flow.typed)
    wait(0.2)
  end
  open(source, "中", 0, 1)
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
        local unsolved = flow.unsolved == pair[1]
        if (problem == nil) == unsolved then failures = failures + 1 end
        report(problem and (unsolved and "未解決 -" or "not ok -") or "ok -", pair[1], flow.name,
          problem and "→ " .. problem .. "、表示「" .. table.concat(toasts, " / ") .. "」"
            or unsolved and "→ 直っています。unsolved を外してください" or "")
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
