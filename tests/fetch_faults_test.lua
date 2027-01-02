-- 貼り付けの予約を最後まで動かし、途切れた応答と遅れた反映を全段階で総当たりする。
-- 実機で見つかった1か所だけを直すと、同じ種類の失敗が別の段階に残る。問い合わせを足しても自動で対象になる。
local test = require("tests.test_helper")
local fakeHs = require("tests.support.fake_hs")

local PIN = "📍"

-- 1回ごとに設定全体を読み直すので、構文解析の結果だけを使い回す。読み込みは毎回やり直し、状態は持ち越さない。
local compiled = {}
local function parsed(path)
  compiled[path] = compiled[path] or assert(loadfile(path))
  return compiled[path]
end
local function start(config)
  table.insert(package.searchers, 2, function(name)
    local module = name:match("^modules%.([%w_]+)$")
    return module and parsed("modules/" .. module .. ".lua")
  end)
  parsed("init.lua")(config)
  table.remove(package.searchers, 2)
end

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
-- 入力の反映を fault.lag 回の確認だけ遅らせる。両方を重ねることもある。fault.keysOnly なら、AX での選択だけは先に反映する。
-- fault.typeAt は、予約先に戻ってから何回目の確認で利用者が x を打つか。
-- fault.freeze は、予約先に戻って fault.freezeAt 回確認した後に、欄が固まる確認の回数。
-- AX は古い値を返し続け、溜まった操作はキー、AX の順に一度に反映する。
-- fault.shown なら、先頭に置く指示の後は、固まっている間も先頭にあるように見せる。
-- fault.seen は、取り消される先頭への移動が AX に見える確認の回数。
-- 続けて送ったキーは1つずつ反映し、途中の選択範囲も AX に見せる。
local function run(flow, fault)
  local hs, state = fakeHs.install()
  local doc = { text = flow.text, at = flow.at, length = flow.length or 0 }
  local queue, now, queries, failed, back, harm = {}, 0, 0, nil, 0, nil
  local moved, bounced, ghost = false, false, -1
  local freeze, thaw, held = 0, 0, { keys = {}, ax = {} }
  local function frozen() return now >= freeze and now < thaw end

  local function apply(change, isKey)
    if frozen() then return table.insert(isKey and held.keys or held.ax, change) end
    if not fault.lag or (fault.keysOnly and not isKey) then return change() end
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
      -- Electron の空行では、ピンを入れると段落区切りの分も増える。
      AXNumberOfCharacters = function()
        return start + units(doc.text) + (flow.paragraphBreak and doc.text ~= flow.text and 1 or 0)
      end,
      AXSelectedTextRange = function()
        if now <= ghost then return { location = 0, length = 0 } end
        return { location = start + doc.at, length = doc.length }
      end,
    }
    local queried = {
      AXStringForRange = function(r)
        local pos = r.location - start + shift
        local first, after = byteIndex(doc.text, pos), byteIndex(doc.text, pos + r.length)
        return first and after and doc.text:sub(first, after - 1) or nil
      end,
      AXLengthForTextMarkerRange = function() return doc.length end,
      AXBoundsForRange = function(r) return { x = 10 + r.location - start, y = 20, w = 0, h = 10 } end,
    }
    local e = element(name, attributes, queried)
    function e:setAttributeValue(_, r)
      local at, length = r.location - start, r.length
      if fault.shown and frozen() then ghost = r.location == 0 and thaw - 1 or -1 end
      -- Tiptap は、先頭にカーソルを置く指示を受け付けても動かさない。一瞬だけ先頭に見えることもある。
      if flow.ignoreStart and r.location == 0 then
        if flow.bounce then apply(function() ghost = now + (fault.seen or 1) end) end
        return self
      end
      apply(function() doc.at, doc.length = at, length end)
      return self
    end
    return e, attributes, queried
  end

  local function axWindow(name, id)
    local window = fakeHs.window(id)
    -- hs.window の操作には AX の上限が効かない。応答しないと分かった後に呼ぶと Hammerspoon ごと止まる。
    for _, method in ipairs({ "isMinimized", "becomeMain", "focus" }) do
      local original = window[method]
      window[method] = function(...)
        if now < back then harm = "応答しない間に " .. method .. " を呼んだ" end
        return original(...)
      end
    end
    local e = element(name .. "のウィンドウ", { AXDocument = "file:///" .. id })
    function e:asHSWindow() return window end
    return e, window
  end
  local function app(name, window, attributes)
    local a = fakeHs.app(name, { windows = { window }, focusedWindow = window })
    function a:isRunning() return true end
    a.ax = element(name, attributes)
    return a
  end

  -- flow.focus は、段落ごとに要素が分かれる欄で予約したときにフォーカスがある場所。
  -- 「移動」では、ピンを入れた後に本文から段落へ移る。
  local body, bodyAttributes, bodyQueries = textArea("入力欄", flow.focus and 3 or 0, flow.focus and -1 or 0)
  local part, partAttributes, partQueries = textArea("段落", 0, 0)
  local otherField = element("コピー元の欄", { AXRole = "AXTextArea" })
  local targetAx, targetWindow = axWindow("予約先", 1)
  local sourceAx, sourceWindow = axWindow("コピー元", 2)
  local target
  target = app("予約先", targetWindow, {
    AXFocusedWindow = function() return target.focused == sourceWindow and sourceAx or targetAx end,
    AXFocusedUIElement = function()
      if target.focused == sourceWindow then return otherField end
      return (flow.focus == "段落" or (flow.focus == "移動" and moved)) and part or body
    end,
  })
  sourceWindow.owner = flow.sameApp and target or nil
  local source = flow.sameApp and target or app("コピー元", sourceWindow, { AXFocusedWindow = sourceAx, AXFocusedUIElement = otherField })
  if flow.focus or flow.ignoreStart then
    -- Chromium の入力欄は、自分自身を編集可能な親として返す。
    local owner = flow.focus and part or body
    local marker = { startMarker = function() return "start" end, endMarker = function() return "end" end }
    partAttributes.AXEditableAncestor, partAttributes.AXHighestEditableAncestor = body, body
    if flow.ignoreStart then bodyAttributes.AXEditableAncestor = body end
    for _, attributes in ipairs({ bodyAttributes, partAttributes }) do
      attributes.AXWindow, attributes.AXSelectedTextMarkerRange = targetAx, marker
    end
    for _, queried in ipairs({ bodyQueries, partQueries }) do
      queried.AXUIElementForTextMarker = function() return owner end
    end
  end
  state.applications = { target, source }
  state.frontmostApplication = target

  local pasted = 0
  hs.axuielement.applicationElement = function(a) return a.ax end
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
      post = function() if down then apply(function() insert(PIN); moved = true end, true) end end,
    }
  end
  hs.eventtap.keyStroke = function(mods, key)
    if key == "c" then
      state.pasteboardChangeCount = state.pasteboardChangeCount + 1
    elseif key == "v" then
      pasted = pasted + 1
      apply(function() insert("中") end, true)
    elseif key == "delete" then
      apply(function() insert("") end, true)
    elseif #mods == 0 then
      apply(function()
        if doc.length > 0 then
          doc.length = 0
        elseif flow.bounce and not bounced then
          -- Tiptap は復帰直後の ← をすぐ元に戻す。AX には、先頭に着いた位置が一瞬だけ見える。選択の解除は戻さない。
          bounced, ghost = true, now + (fault.seen or 1)
        elseif doc.boundary then
          -- 前の段落の末尾に移っても、AX の位置は変わらない。
          doc.boundary = false
        elseif doc.at > 0 then
          doc.at = byteIndex(doc.text, doc.at - 1) and doc.at - 1 or doc.at - 2
        elseif flow.focus or flow.blocks then
          harm = "前の段落へ抜けた"
        end
      end, true)
    else
      apply(function()
        local step = key == "right" and 1 or -1
        local stop = doc.at + doc.length + step
        if not byteIndex(doc.text, stop) then stop = stop + step end
        if stop >= doc.at and stop <= units(doc.text) then doc.length = stop - doc.at end
      end, true)
    end
  end

  -- 監視をすぐに止めると、順番を待っていたキーは失われる。時間を置いて止めれば届く。
  local stoppedAt
  local doAfter, newTap = hs.timer.doAfter, hs.eventtap.new
  hs.timer.doAfter = function(delay, fn)
    local timer = doAfter(delay, fn)
    timer.due = state.now + delay
    return timer
  end
  hs.eventtap.new = function(...)
    local tap = newTap(...)
    local stop = tap.stop
    function tap:stop() stoppedAt = now; return stop(self) end
    return tap
  end

  start({ hotkeys = {
    { "ctrl+v", reservePaste = true },
    { "cmd+c", bringBack = true },
  } })
  local reserve, bringBack = state.hotkeys[1], state.hotkeys[2]
  local function tick(count)
    for _ = 1, count do
      -- 予約が終わり、送ったキーもすべて反映されたら、あとは待つだけになる。
      if not bringBack.enabled and not queue[1] and now >= thaw then return end
      now, state.now = now + 1, state.now + 0.02
      if now == thaw then
        -- 固まる前に送った操作が先。
        while queue[1] do table.remove(queue, 1).change() end
        local before = doc.at
        for _, change in ipairs(held.keys) do change() end
        -- Tiptap は、溜まった ← をまとめて処理した後に元の位置へ戻すこともある。
        if flow.bounce and doc.at == 0 and doc.length == 0 then doc.at = before end
        for _, change in ipairs(held.ax) do change() end
      end
      while queue[1] and queue[1].due <= now and not frozen() do table.remove(queue, 1).change() end
      local timer = state.timers[#state.timers]
      if timer and timer.running and (not timer.due or state.now >= timer.due) then
        timer.callback()
        if timer.due then stoppedAt = nil end
      end
    end
  end

  queries = 0
  reserve.pressedFn()
  tick(12)
  if bringBack.enabled then
    if flow.typed then insert(flow.typed) end
    if flow.before then
      doc.at = flow.at
      insert(flow.before)
    end
    if flow.caret then doc.at, doc.length = flow.caret, flow.caretLength or 0 end
    doc.boundary = flow.boundary
    if flow.sameApp then
      target.focused = sourceWindow
    elseif flow.cancel ~= "その場" then
      state.activate(source)
    end
    if flow.back then
      -- 自分で予約先に戻って書き足し、もう一度移動する。
      state.activate(target)
      tick(3)
      insert(flow.back)
      state.activate(source)
    end
    if flow.cancel then reserve.pressedFn() else bringBack.pressedFn() end
    tick(4)
    if fault.freeze then
      freeze = now + fault.freezeAt
      thaw = freeze + fault.freeze
    end
    if state.frontmostApplication ~= target then state.activate(target) end
    if fault.typeAt then
      tick(fault.typeAt)
      local tap = state.eventtaps[#state.eventtaps]
      -- 1打目で予約が終わっても、2打目まで届く。
      for _ = 1, 2 do
        local lost = stoppedAt == now
        if tap and tap.started then lost = tap:send("keyDown", "x") end
        if not lost then apply(function() insert("x") end, true) end
      end
    end
    tick(100)
  end

  local message = table.concat(state.alerts, " / ")
  if fault.typeAt then
    -- どこで割り込んでも、利用者の文字は消えず、予約も終わる。
    local function own(text) return (text:gsub("[x]", ""):gsub(PIN, ""):gsub("中", "")) end
    if own(doc.text) == own(flow.expected) and select(2, doc.text:gsub("x", "")) == 2 and not bringBack.enabled and not harm then return queries end
    return queries, string.format("%d回目の確認で x を2回打つ%s → 本文「%s」、表示「%s」", fault.typeAt,
      fault.lag and "（反映も遅れる）" or fault.freeze and "（欄は固まっている）" or "", doc.text, message)
  end
  -- ピンを入れる前なら、本文を変えずに知らせて断ってもよい。もう一度押せば済む。
  -- 1回だけの失敗では断らずに取り直す。
  local refused = fault.outage and doc.text == flow.text and message ~= "" and pasted == 0
    and doc.at == flow.at and doc.length == (flow.length or 0)
  -- ⌘C を押した場所が分からない間は、コピーだけして知らせれば、予約が続くのでもう一度押せる。
  local copiedOnly = fault.outage and flow.sameApp and bringBack.enabled and message:find("コピーだけしました", 1, true)
    and state.pasteboardChangeCount == 1 and pasted == 0
  -- 取り消した後は、続きを書いていた位置にカーソルを戻す。
  local caret = flow.restored or flow.at + units((flow.typed or "") .. (flow.back or ""))
  local restored = not flow.cancel or (doc.at == caret and doc.length == 0)
  if not harm and ((doc.text == flow.expected and restored) or refused or copiedOnly) then return queries end
  return queries, string.format("%s → 本文「%s」、選択 %d+%d、表示「%s」%s",
    failed and string.format("%d回目の問い合わせ（%s）から%s失敗%s", fault.query, failed,
      fault.outage and "確認 " .. fault.outage .. " 回の間" or "1回だけ", fault.lag and "し、反映も遅れる" or "")
      or fault.lag and string.format("%sの反映が確認 %d 回分だけ遅れる", fault.keysOnly and "キー" or "操作", fault.lag)
      or fault.freeze and string.format("戻って確認 %d 回の後、%d 回の間だけ固まる%s", fault.freezeAt, fault.freeze, fault.shown and "（先頭に見える）" or "") or "失敗なし",
    doc.text, doc.at, doc.length, message, harm and "、" .. harm or "")
end

local FOCUS = {
  ["本文"] = "段落単位の入力欄でも、",
  ["段落"] = "段落にフォーカスがある入力欄でも、",
  ["移動"] = "フォーカスが本文から段落に移る入力欄でも、",
}
for _, flow in ipairs({
  { name = "持ち帰り", text = "前後尾", at = 1, expected = "前中後尾" },
  { name = "追記してからの持ち帰り", text = "前後尾", at = 1, typed = "続", expected = "前中続後尾" },
  { name = "自分で戻って追記してからの持ち帰り", text = "前後尾", at = 1, typed = "続", back = "き", expected = "前中続き後尾" },
  { name = "文字を選択してからの持ち帰り", text = "前素材後", at = 1, length = 2, expected = "前中素材後" },
  { name = "同じアプリの別ウィンドウからの持ち帰り", text = "前後尾", at = 1, sameApp = true, expected = "前中後尾" },
  { name = "先頭での持ち帰り", text = "後尾", at = 0, expected = "中後尾" },
  -- ブロックごとに欄が分かれるエディタでは、先頭の ← で前のブロックに移る。
  { name = "ブロックの先頭での持ち帰り", text = "後尾", at = 0, blocks = true, expected = "中後尾" },
  { name = "空のブロックでの持ち帰り", text = "", at = 0, blocks = true, expected = "中" },
  { name = "先頭に戻せない欄での持ち帰り", text = "", at = 0, typed = "続", ignoreStart = true, expected = "中続" },
  { name = "先頭への移動が戻される欄での持ち帰り", text = "後尾", at = 0, ignoreStart = true, bounce = true, expected = "中後尾" },
  { name = "先頭への移動が戻される空欄での持ち帰り", text = "", at = 0, ignoreStart = true, bounce = true, expected = "中" },
  { name = "段落の境目から先頭に戻る持ち帰り", text = "後尾", at = 0, ignoreStart = true, bounce = true, boundary = true, expected = "中後尾" },
  { name = "先頭にカーソルを移してからの持ち帰り", text = "後尾", at = 0, caret = 0, ignoreStart = true, expected = "中後尾" },
  { name = "空行での持ち帰り", text = "前\n\n後", at = 2, paragraphBreak = true, expected = "前\n中\n後" },
  { name = "手前に別のピンを足した後の持ち帰り", text = "前\n\n後", at = 2, paragraphBreak = true, before = PIN,
    expected = "前\n📍📍\n後" },
  { name = "取り消し", text = "前後尾", at = 1, cancel = true, expected = "前後尾" },
  { name = "その場での取り消し", text = "前後尾", at = 1, cancel = "その場", expected = "前後尾" },
  { name = "先頭での取り消し", text = "後尾", at = 0, cancel = true, expected = "後尾" },
  { name = "ブロックの先頭での取り消し", text = "後尾", at = 0, blocks = true, cancel = true, expected = "後尾" },
  { name = "先頭への移動が戻される欄での取り消し", text = "後尾", at = 0, ignoreStart = true, bounce = true, cancel = true, expected = "後尾" },
  { name = "先頭への移動が戻される空欄での取り消し", text = "", at = 0, ignoreStart = true, bounce = true, cancel = true, expected = "" },
  { name = "全体を選択したまま離れた後の持ち帰り", text = "後尾", at = 0, caret = 0, caretLength = 4, ignoreStart = true, bounce = true, expected = "中後尾" },
  { name = "ピンを選択したまま離れた後の持ち帰り", text = "後尾", at = 0, caret = 0, caretLength = 2, ignoreStart = true, bounce = true, expected = "中後尾" },
  { name = "ブロックの先頭でピンを選択したまま離れた後の持ち帰り", text = "後尾", at = 0, caret = 0, caretLength = 2, blocks = true, expected = "中後尾" },
  { name = "途中のピンを選択したまま離れた後の持ち帰り", text = "前後尾", at = 1, caret = 1, caretLength = 2, expected = "前中後尾" },
  { name = "全体を選択したまま離れた後の取り消し", text = "後尾", at = 0, caret = 0, caretLength = 4, restored = 2, ignoreStart = true, bounce = true,
    cancel = true, expected = "後尾" },
  { name = "ブロックの先頭でピンの後ろを選択したまま離れた後の取り消し", text = "後尾", at = 0, caret = 2, caretLength = 2, restored = 2, blocks = true,
    cancel = true, expected = "後尾" },
  { name = "先頭にカーソルを移してからの取り消し", text = "後尾", at = 0, caret = 0, ignoreStart = true, bounce = true, cancel = true, expected = "後尾" },
  { name = "追記してからの取り消し", text = "前後尾", at = 1, typed = "続", cancel = true, expected = "前続後尾" },
  { name = "文字を選択してからの取り消し", text = "前素材後", at = 1, length = 2, cancel = true, expected = "前素材後" },
}) do
  for _, focus in ipairs((flow.ignoreStart or flow.blocks) and { false } or { false, "本文", "段落", "移動" }) do
    local case = {}
    for key, value in pairs(flow) do case[key] = value end
    case.focus = focus or nil
    test.test((FOCUS[focus] or "") .. flow.name .. "は AX の応答が途切れても反映が遅れても、完了するか本文を変えずに断る", function()
      local queries, problem = run(case, {})
      test.truthy(not problem, problem)
      test.truthy(queries > 40, "AX の問い合わせを数えられていません")
      local problems = {}
      local function try(fault)
        local _, found = run(case, fault)
        table.insert(problems, found)
      end
      for query = 1, queries do
        try({ query = query })
        try({ query = query, outage = 5 })
        try({ query = query, lag = 3 })
      end
      -- 1回ずつ変えて、切り替えややり直しを決める直前・直後に反映される場合も通す。
      for lag = 1, flow.blocks and 5 or 8 do
        try({ lag = lag })
        try({ lag = lag, keysOnly = true })
        if flow.bounce then
          for seen = 2, 4 do try({ lag = lag, seen = seen }) end
        end
      end
      -- ブロックごとの欄では、固まっている間に ← へ切り替えて前へ抜け、中止することがある。
      for _, freeze in ipairs(flow.blocks and {} or { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 20, 35 }) do
        for freezeAt = 0, 8 do
          try({ freeze = freeze, freezeAt = freezeAt })
          if flow.ignoreStart then try({ freeze = freeze, freezeAt = freezeAt, shown = true }) end
        end
      end
      -- 選択を残して離れた後は、打った文字が利用者自身の選択を置き換える。
      for count = 0, flow.caretLength and -1 or 14 do
        try({ typeAt = count })
        try({ typeAt = count, lag = 2 })
        if not flow.blocks then try({ typeAt = count, freeze = 20, freezeAt = 0, shown = flow.ignoreStart }) end
      end
      test.truthy(#problems == 0, table.concat(problems, "\n"))
    end)
  end
end
