-- 貼り付けの予約を最後まで動かし、途切れた応答と遅れた反映を全段階で総当たりする。
-- 実機で見つかった1か所だけを直すと、同じ種類の失敗が別の段階に残る。問い合わせを足しても自動で対象になる。
local test = require("tests.test_helper")
local fakeHs = require("tests.support.fake_hs")

local PIN = "📍"

-- AX の位置は UTF-16 単位。範囲外や文字の途中なら nil。
local function byteIndex(text, offset)
  for pos, code in utf8.codes(text) do
    if offset <= 0 then return offset == 0 and pos or nil end
    offset = offset - (code > 0xffff and 2 or 1)
  end
  return offset == 0 and #text + 1 or nil
end

local function units(text)
  local n = 0
  for _, code in utf8.codes(text) do n = n + (code > 0xffff and 2 or 1) end
  return n
end

-- fault.query 回目の AX の問い合わせから fault.outage 回の確認の間（なければその1回だけ）失敗させるか、
-- 入力の反映を fault.lag 回の確認だけ遅らせる。
-- 続けて送ったキーは1つずつ反映し、途中の選択範囲も AX に見せる。
local function run(flow, fault)
  local hs, state = fakeHs.install()
  local doc = { text = flow.text, at = flow.at, length = flow.length or 0 }
  local queue, now, queries, failed, back, blocked = {}, 0, 0, nil, 0, nil

  local function apply(change)
    if not fault.lag then return change() end
    local last = queue[#queue]
    table.insert(queue, { due = math.max(now + fault.lag, last and last.due + 1 or 0), change = change })
  end
  local function insert(text)
    local first, after = byteIndex(doc.text, doc.at), byteIndex(doc.text, doc.at + doc.length)
    doc.text = doc.text:sub(1, first - 1) .. text .. doc.text:sub(after)
    doc.at, doc.length = doc.at + units(text), 0
  end

  local function element(name, attributes, queried)
    local e = {}
    local function answer(what, value)
      queries = queries + 1
      if queries == fault.query then
        failed, back = name .. " の " .. what, now + (fault.outage or 0)
        return nil, "Messaging failed"
      end
      if now < back then return nil, "Messaging failed" end
      return value
    end
    function e:setTimeout() return self end
    function e:isValid() return answer("isValid", true) end
    function e:attributeValue(key)
      local value = attributes[key]
      if type(value) == "function" then value = value() end
      return answer(key, value)
    end
    function e:parameterizedAttributeValue(key, arg) return answer(key, queried[key] and queried[key](arg)) end
    function e:parameterizedAttributeNames() return { "AXStringForRange" } end
    function e:isAttributeSettable() return true end
    return e
  end

  -- start は本文の先頭から段落までの距離。shift は書式のある本文で、読み取りの位置だけがずれる分。
  local function textArea(name, start, shift)
    local attributes = {
      AXRole = "AXTextArea", AXEnabled = true,
      AXNumberOfCharacters = function() return start + units(doc.text) end,
      AXSelectedTextRange = function() return { location = start + doc.at, length = doc.length } end,
    }
    local queried = {
      AXStringForRange = function(r)
        local pos = r.location - start + shift
        local first, after = byteIndex(doc.text, pos), byteIndex(doc.text, pos + r.length)
        return first and after and doc.text:sub(first, after - 1) or nil
      end,
      AXLengthForTextMarkerRange = function() return doc.length end,
    }
    local e = element(name, attributes, queried)
    function e:setAttributeValue(_, r)
      local at, length = r.location - start, r.length
      apply(function() doc.at, doc.length = at, length end)
      return self
    end
    return e, attributes, queried
  end

  local function app(name, id, field)
    local window = fakeHs.window(id)
    -- hs.window の操作には AX の上限が効かない。応答しないと分かった後に呼ぶと Hammerspoon ごと止まる。
    for _, method in ipairs({ "isMinimized", "becomeMain", "focus" }) do
      local original = window[method]
      window[method] = function(...)
        if now < back and failed:find("isValid", 1, true) then blocked = method end
        return original(...)
      end
    end
    local a = fakeHs.app(name, { windows = { window }, focusedWindow = window })
    function a:isRunning() return true end
    local axWindow = element(name .. "のウィンドウ", { AXDocument = "file:///" .. id })
    function axWindow:asHSWindow() return window end
    a.ax = element(name, { AXFocusedWindow = axWindow, AXFocusedUIElement = field })
    return a, axWindow
  end

  local field, body, bodyQueries = textArea("入力欄", flow.paragraph and 3 or 0, flow.paragraph and -1 or 0)
  local target, targetWindow = app("予約先", 1, field)
  if flow.paragraph then
    local part, attributes = textArea("段落", 0, 0)
    local marker = { startMarker = function() return "start" end, endMarker = function() return "end" end }
    attributes.AXEditableAncestor, attributes.AXHighestEditableAncestor = field, field
    for _, owner in ipairs({ body, attributes }) do
      owner.AXWindow, owner.AXSelectedTextMarkerRange = targetWindow, marker
    end
    bodyQueries.AXUIElementForTextMarker = function() return part end
  end
  local source = app("コピー元", 2, element("コピー元の欄", { AXRole = "AXTextArea" }))
  state.applications = { target, source }
  state.frontmostApplication = target

  local pasted = 0
  hs.axuielement.applicationElement = function(a) return a.ax end
  hs.hash = { SHA256 = function(text) return "hash:" .. text end }
  hs.pasteboard.allContentTypes = function() return { { "public.utf8-plain-text" } } end
  hs.eventtap.isSecureInputEnabled = function() return false end
  hs.eventtap.checkKeyboardModifiers = function() return {} end
  hs.eventtap.event.types.keyDown = "keyDown"
  hs.keycodes.currentSourceID = function() return "kana" end
  hs.caffeinate = { watcher = { new = function()
    return { start = function(self) return self end, stop = function() end }
  end } }
  hs.eventtap.event.newKeyEvent = function(_, _, down)
    return {
      setUnicodeString = function(self) return self end,
      post = function() if down then apply(function() insert(PIN) end) end end,
    }
  end
  hs.eventtap.keyStroke = function(_, key)
    if key == "c" then
      state.pasteboardChangeCount = state.pasteboardChangeCount + 1
    elseif key == "v" then
      pasted = pasted + 1
      apply(function() insert("中") end)
    elseif key == "delete" then
      apply(function() insert("") end)
    else
      apply(function()
        local step = key == "right" and 1 or -1
        local stop = doc.at + doc.length + step
        if not byteIndex(doc.text, stop) then stop = stop + step end
        if stop >= doc.at and stop <= units(doc.text) then doc.length = stop - doc.at end
      end)
    end
  end

  assert(loadfile("init.lua"))({ hotkeys = {
    { "ctrl+v", reservePaste = true },
    { "cmd+c", bringBack = true },
  } })
  local reserve, bringBack = state.hotkeys[1], state.hotkeys[2]
  local function tick(count)
    for _ = 1, count do
      now, state.now = now + 1, state.now + 0.02
      while queue[1] and queue[1].due <= now do table.remove(queue, 1).change() end
      local timer = state.timers[#state.timers]
      if timer and timer.running then timer.callback() end
    end
  end

  queries = 0
  reserve.pressedFn()
  tick(12)
  if bringBack.enabled then
    if flow.typed then insert(flow.typed) end
    state.activate(source)
    if flow.cancel then reserve.pressedFn() else bringBack.pressedFn() end
    tick(4)
    if state.frontmostApplication ~= target then state.activate(target) end
    tick(100)
  end

  local message = table.concat(state.alerts, " / ")
  -- ピンを入れる前なら、本文を変えずに知らせて断ってもよい。もう一度押せば済む。
  -- 1回の失敗で断るのは、予約先の欄をまだ特定できていないときに限る。
  local refused = doc.text == flow.text and not flow.cancel and message ~= "" and pasted == 0
    and (fault.outage or (failed and failed:find("AXFocused", 1, true)))
  -- 取り消した後は、予約前のカーソルか選択範囲に戻す。
  local restored = not flow.cancel or (doc.at == flow.at and doc.length == (flow.length or 0))
  if not blocked and ((doc.text == flow.expected and restored) or refused) then return queries end
  return queries, string.format("%s → 本文「%s」、選択 %d+%d、表示「%s」%s",
    failed and string.format("%d回目の問い合わせ（%s）から%s失敗", fault.query, failed,
      fault.outage and "確認 " .. fault.outage .. " 回の間" or "1回だけ")
      or fault.lag and string.format("反映が確認 %d 回分だけ遅れる", fault.lag) or "失敗なし",
    doc.text, doc.at, doc.length, message, blocked and "、応答しない間に " .. blocked .. " を呼んだ" or "")
end

for _, flow in ipairs({
  { name = "持ち帰り", text = "前後尾", at = 1, expected = "前中後尾" },
  { name = "追記してからの持ち帰り", text = "前後尾", at = 1, typed = "続", expected = "前中続後尾" },
  { name = "選択範囲への持ち帰り", text = "前素材後", at = 1, length = 2, expected = "前中後" },
  { name = "取り消し", text = "前後尾", at = 1, cancel = true, expected = "前後尾" },
  { name = "選択範囲からの取り消し", text = "前素材後", at = 1, length = 2, cancel = true, expected = "前素材後" },
}) do
  for _, paragraph in ipairs({ false, true }) do
    flow.paragraph = paragraph
    local case = {}
    for key, value in pairs(flow) do case[key] = value end
    test.test((paragraph and "段落単位の入力欄でも、" or "") .. flow.name .. "は AX の応答が途切れても反映が遅れても、完了するか本文を変えずに断る", function()
      local queries, problem = run(case, {})
      test.truthy(not problem, problem)
      test.truthy(queries > 40, "AX の問い合わせを数えられていません")
      local problems = {}
      for query = 1, queries do
        for _, outage in ipairs({ false, 5 }) do
          _, problem = run(case, { query = query, outage = outage or nil })
          table.insert(problems, problem)
        end
      end
      for _, lag in ipairs({ 1, 2, 3, 5 }) do
        _, problem = run(case, { lag = lag })
        table.insert(problems, problem)
      end
      test.truthy(#problems == 0, table.concat(problems, "\n"))
    end)
  end
end
