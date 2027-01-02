local test = require("tests.test_helper")
local fakeHs = require("tests.support.fake_hs")

-- AX の範囲は UTF-16 単位。テスト中の入力欄も 📍 や 🍏 を2単位で扱う。
local function byteIndex(text, offset)
  for pos, code in utf8.codes(text) do
    if offset == 0 then return pos end
    offset = offset - (code > 0xffff and 2 or 1)
  end
  if offset == 0 then return #text + 1 end
end

local function replace(field, text)
  local r = field.AXSelectedTextRange
  local first = assert(byteIndex(field.text, r.location))
  local after = assert(byteIndex(field.text, r.location + r.length))
  field.text = field.text:sub(1, first - 1) .. text .. field.text:sub(after)
  local size = 0
  for _, code in utf8.codes(text) do size = size + (code > 0xffff and 2 or 1) end
  if field.AXNumberOfCharacters then
    field.AXNumberOfCharacters = field.AXNumberOfCharacters + size - r.length
  end
  field.AXSelectedTextRange = { location = r.location + size, length = 0 }
end

local function element(attributes)
  function attributes:setTimeout(value) self.timeout = value; return self end
  function attributes:isValid() return not self.invalid end
  function attributes:attributeValue(name)
    test.equal(0.05, self.timeout)
    test.truthy(name ~= "AXValue" and name ~= "AXSelectedText", "入力欄全体や選択した文章を読まない")
    return self[name]
  end
  function attributes:isAttributeSettable(name)
    test.equal("AXSelectedTextRange", name)
    return not self.readOnly
  end
  function attributes:parameterizedAttributeNames()
    return self.noString and {} or { "AXStringForRange" }
  end
  function attributes:parameterizedAttributeValue(name, range)
    test.equal(0.05, self.timeout)
    test.equal("AXStringForRange", name)
    test.equal(2, range.length, "ピン1個分だけを照合する")
    if self.noString then return nil end
    local first = byteIndex(self.text, range.location)
    local after = byteIndex(self.text, range.location + range.length)
    if first and after then return self.text:sub(first, after - 1) end
  end
  function attributes:setAttributeValue(name, range)
    test.equal(0.05, self.timeout)
    test.equal("AXSelectedTextRange", name)
    if self.setFailure then return nil end
    if self.ignoreSelection or (self.ignoreStart and range.location == 0) then return self end
    local function apply()
      self.AXSelectedTextRange = { location = range.location, length = range.length }
      -- Electron の段落末では、AX の長さが合っていても次の段落の先頭まで選ばれる。
      self.spansBreak = range.location + range.length == self.paragraphEnd
    end
    if self.deferSelection then self.apply = apply else apply() end
    return self
  end
  return attributes
end

local function app(name, id)
  local window = fakeHs.window(id)
  local a = fakeHs.app(name, { windows = { window }, focusedWindow = window })
  function a:isRunning() return not self.quit end
  local axWindow = element({ AXDocument = "file:///example" })
  function axWindow:asHSWindow() return window end
  a.ax = element({
    AXFocusedWindow = axWindow,
    AXFocusedUIElement = element({
      AXRole = "AXTextArea", AXEnabled = true, text = "🍏後尾",
      AXSelectedTextRange = { location = 2, length = 0 }, AXNumberOfCharacters = 4,
    }),
  })
  return a
end

local function boot(returnChord)
  local hs, state = fakeHs.install()
  local target, source, other = app("Writer", 1), app("Source", 2), app("Other", 3)
  state.applications = { Writer = target, Source = source, Other = other }
  state.frontmostApplication = target
  state.contentTypes = { { "public.utf8-plain-text" } }
  state.inputSource = "kana"
  hs.axuielement.applicationElement = function(a) return a.ax end
  hs.axuielement.observer = { new = function(pid)
    test.equal(target:pid(), pid)
    local observer = {}
    function observer:addWatcher(field, name)
      test.equal(target.ax.AXFocusedUIElement, field)
      test.equal("AXValueChanged", name)
      if field.noWatcher then error("通知なし") end
      return self
    end
    function observer:callback(fn) self.changed = fn; return self end
    function observer:start() self.running = true; return self end
    function observer:stop() self.running = false end
    state.observer = observer
    return observer
  end }
  hs.pasteboard.allContentTypes = function() return state.contentTypes end
  hs.eventtap.isSecureInputEnabled = function() return state.secure or false end
  hs.eventtap.checkKeyboardModifiers = function() return state.mods or {} end
  hs.eventtap.event.types.keyDown = "keyDown"
  hs.keycodes.currentSourceID = function(value)
    if not value then return state.inputSource end
    state.inputSource = value
    return true
  end

  state.pinEvents = {}
  hs.eventtap.event.newKeyEvent = function(_, _, down)
    local event = {}
    function event:setUnicodeString(text) self.text = text; return self end
    function event:post(dest)
      test.equal(target, dest)
      test.equal(target, state.frontmostApplication)
      test.equal("📍", self.text)
      table.insert(state.pinEvents, down and "down" or "up")
      if down then
        local f = target.ax.AXFocusedUIElement
        test.equal(0, f.AXSelectedTextRange.length, "元の選択範囲を入力で消さない")
        local function typePin() replace(f, self.text) end
        if state.deferPin then state.insert = typePin else typePin() end
      end
    end
    return event
  end
  local keyStroke = hs.eventtap.keyStroke
  hs.eventtap.keyStroke = function(mods, key, delay, dest)
    keyStroke(mods, key, delay, dest)
    if key == "right" or key == "left" then
      test.equal(target, dest)
      test.equal(target, state.frontmostApplication)
      local f = target.ax.AXFocusedUIElement
      local r = f.AXSelectedTextRange
      if f.ignoreArrow then return end
      test.equal(0, r.length)
      if key == "left" then
        test.equal(2, r.location, "先頭のピンの直後から戻る")
        test.equal(0, #mods)
        if f.dropLeft then f.dropLeft = false; return end
        if f.spansBreak then f.spansBreak = false; return end
        f.AXSelectedTextRange = { location = 0, length = 0 }
        return
      end
      test.equal("shift", table.concat(mods, "+"))
      local pos = assert(byteIndex(f.text, r.location + r.length))
      local width = utf8.codepoint(f.text, pos) > 0xffff and 2 or 1
      local function apply() f.AXSelectedTextRange = { location = r.location, length = r.length + width } end
      if f.deferArrow then f.arrow = apply else apply() end
      return
    end
    if key == "v" or key == "delete" then
      test.equal(target, dest)
      test.equal(target, state.frontmostApplication)
      local f = target.ax.AXFocusedUIElement
      local range = f.AXSelectedTextRange
      test.truthy(not f.spansBreak, "次の段落を巻き込まない")
      test.equal(2, range.length)
      test.equal("📍", f:parameterizedAttributeValue("AXStringForRange", { location = range.location, length = 2 }))
      replace(f, key == "delete" and "" or "中")
      if key == "delete" and f.paragraphEnd then f.paragraphEnd = f.paragraphEnd - 2 end
    end
  end

  local watcher = { systemWillSleep = 1, screensDidLock = 2, sessionDidResignActive = 3 }
  hs.caffeinate = { watcher = watcher }
  function watcher.new(fn)
    state.sleep = { callback = fn }
    function state.sleep:start() self.active = true; return self end
    function state.sleep:stop() self.active = false end
    return state.sleep
  end

  assert(loadfile("init.lua"))({ hotkeys = {
    { "ctrl+v", reservePaste = true },
    { "ctrl+g", app = "Other" },
    { returnChord or "cmd+c", bringBack = true },
  } })
  state.toggle = state.hotkeys[1].pressedFn
  state.take = state.hotkeys[3].pressedFn
  state.key = state.hotkeys[3]
  function state.tick(seconds)
    state.now = state.now + (seconds or 0.02)
    local timer = state.timers[#state.timers]
    if timer and timer.running then timer.callback() end
  end
  function state.drain()
    for _ = 1, 5 do state.tick() end
  end
  function state.reserve()
    state.toggle()
    state.drain()
  end
  function state.depart()
    state.reserve()
    test.equal(0, source.focused.focusCount)
    test.equal(target, state.frontmostApplication)
    test.equal(0, #state.launchedApps)
    state.activate(source)
    test.equal(true, state.key.enabled)
  end
  function state.copy()
    state.take()
    state.tick()
    test.equal(1, #state.keyStrokes, "予約確認中でもコピーを1回送る")
    test.equal("c", state.keyStrokes[1].key)
    test.equal(source, state.keyStrokes[1].application)
    state.pasteboardChangeCount = state.pasteboardChangeCount + 1
    state.tick()
  end
  function state.finished()
    test.equal(false, state.key.enabled)
    test.equal(true, state.menubars[1].deleted)
    test.equal(false, state.sleep.active)
    test.truthy(not state.observer or not state.observer.running)
    for _, tap in ipairs(state.eventtaps) do test.equal(false, tap.started) end
    for _, timer in ipairs(state.timers) do test.equal(false, timer.running) end
  end
  return state, target, source, other
end

local function expectKeys(state, expected)
  local keys = {}
  for _, event in ipairs(state.keyStrokes) do
    local mods = table.concat(event.mods, "+")
    table.insert(keys, (mods == "" and "" or mods .. "+") .. event.key)
  end
  test.equal(expected, table.concat(keys, " "))
end

test.test("段落間の空行や案内文が消える欄でも、入力前後の同じ位置でピンを確認する", function()
  for _, example in ipairs({
    { before = "一行目\n三行目", at = 3, count = 7, after = "一行目📍三行目", marked = 10, result = "一行目中三行目" },
    { before = "案内文", at = 0, count = 37, after = "📍", marked = 2, result = "中" },
  }) do
    local state, target, source = boot()
    local f = target.ax.AXFocusedUIElement
    f.text, f.AXNumberOfCharacters = example.before, example.count
    f.AXSelectedTextRange = { location = example.at, length = 0 }
    state.toggle()
    f.text, f.AXNumberOfCharacters = example.after, example.marked
    state.drain()
    state.activate(source)
    state.copy()
    state.activate(target)
    state.drain()
    state.finished()
    test.equal(example.result, f.text)
    test.equal(0, #state.alerts)
  end
end)

test.test("移動でカーソルが先頭へ戻るか一時的に読めなくても、新しく現れたピンを確認できる", function()
  for _, hidden in ipairs({ false, true }) do
    local state, target, source = boot()
    local f = target.ax.AXFocusedUIElement
    state.toggle()
    state.activate(source)
    local previous = f.AXSelectedTextRange
    f.AXSelectedTextRange = { location = 0, length = 0 }
    if hidden then f.AXSelectedTextRange = nil end
    state.copy()
    test.equal(1, target.focused.focusCount)
    f.AXSelectedTextRange = previous
    state.activate(target)
    state.drain()
    state.finished()
    test.equal("🍏中後尾", f.text)
  end
end)

test.test("入力前からあるピンをカーソルの移動や別の位置への追記だけで予約しない", function()
  for _, change in ipairs({ "move", "grow", "unknown" }) do
    local state, target = boot()
    local f = target.ax.AXFocusedUIElement
    f.text = "🍏📍"
    if change == "unknown" then f.AXNumberOfCharacters = nil end
    state.deferPin = true
    state.toggle()
    f.AXSelectedTextRange.location = 4
    if change == "grow" then f.text, f.AXNumberOfCharacters = "🍏📍後尾", 6 end
    state.tick()
    state.tick(2)
    state.finished()
    test.contains(state.alerts[1], "予約できませんでした")
    test.contains(state.alerts[1], "残っていたら消し")
    test.equal(0, #state.keyStrokes)
  end
end)

test.test("ピンの確認を待たずにコピーし、予約が失敗してもコピーは失わない", function()
  for _, pending in ipairs({ "insert", "confirm" }) do
    local state, target, source = boot()
    local f = target.ax.AXFocusedUIElement
    if pending == "insert" then f.AXSelectedTextRange.length, f.ignoreSelection = 1, true end
    state.deferPin = true
    state.toggle()
    state.activate(source)
    state.copy()
    state.tick(2)
    state.finished()
    test.equal(1, state.pasteboardChangeCount)
    test.equal(1, #state.keyStrokes)
    test.equal(0, target.focused.focusCount)
    test.contains(state.alerts[1], "予約できませんでした")
    if pending == "confirm" then
      test.contains(state.alerts[1], "コピー済み")
      test.contains(state.alerts[1], "⌘V")
      test.truthy(not state.alerts[1]:find("消してください"))
    end
  end
end)

test.test("先にコピーが完了したらピンを確認するまで戻らず、内容が変われば中止する", function()
  for _, changed in ipairs({ false, true }) do
    local state, target, source = boot()
    state.deferPin = true
    state.toggle()
    state.activate(source)
    state.copy()
    test.equal(0, target.focused.focusCount)
    if changed then state.pasteboardChangeCount = 2 end
    state.insert()
    state.tick()
    test.equal(changed and 0 or 1, target.focused.focusCount)
    state.activate(target)
    state.drain()
    state.finished()
    test.equal(changed and "🍏📍後尾" or "🍏中後尾", target.ax.AXFocusedUIElement.text)
  end
end)

test.test("予約の期限直前に押したコピーも届くが、期限後のピンを使わない", function()
  local state, target, source = boot()
  state.deferPin = true
  state.toggle()
  state.tick(1.47)
  state.activate(source)
  state.copy()
  state.insert()
  state.drain()
  state.finished()
  expectKeys(state, "cmd+c")
  test.equal(0, target.focused.focusCount)
  test.contains(state.alerts[1], "予約できませんでした")
end)

test.test("Ctrl+V で本文にピンを1つ入力し、移動先の Cmd+C でそのピンだけを置き換える", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  test.equal(false, state.key.enabled)
  state.depart()
  test.equal("🍏📍後尾", f.text)
  test.equal("down,up", table.concat(state.pinEvents, ","))
  test.equal(0, state.pasteboardChangeCount)
  test.equal(0, #state.keyStrokes)
  test.contains(state.menubars[1].title, "Writer")
  test.contains(state.menubars[1].title, "⌘C")
  state.tick(180)
  test.equal(true, state.key.enabled)
  state.copy()
  test.equal(1, target.focused.focusCount)
  test.equal(1, #state.keyStrokes, "前面化が済むまでは貼らない")
  state.activate(target)
  state.drain()
  state.finished()
  expectKeys(state, "cmd+c shift+right cmd+v")
  test.equal("cmd", state.keyStrokes[3].mods[1])
  test.equal("v", state.keyStrokes[3].key)
  test.equal(target, state.keyStrokes[3].application)
  test.equal("🍏中後尾", f.text)
  test.equal(0, #state.alerts)
end)

test.test("ピンの直後に書き足してから別のアプリでコピーすると、追記を残してピンだけが置き換わる", function()
  for _, text in ipairs({ "字", "を調べて。", "の続き\n🍎と📍" }) do
    local state, target, source = boot()
    local f = target.ax.AXFocusedUIElement
    state.reserve()
    replace(f, text)
    state.activate(source)
    state.copy()
    state.activate(target)
    state.drain()
    state.finished()
    test.equal("🍏中" .. text .. "後尾", f.text)
    expectKeys(state, "cmd+c shift+right cmd+v")
    test.equal(0, #state.alerts)
  end
end)

test.test("ピンを確認する前に続けて入力しても、動いたカーソルに追記分を含めて照合する", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  state.toggle()
  replace(f, "の続き🍎")
  state.activate(source)
  state.take()
  state.drain()
  test.equal(1, #state.keyStrokes)
  state.pasteboardChangeCount = 1
  state.tick()
  state.activate(target)
  state.drain()
  state.finished()
  test.equal("🍏中の続き🍎後尾", f.text)
end)

test.test("選択範囲の先頭にピンを入れた後で追記したら、追記も元の範囲も巻き込まない", function()
  for _, cancel in ipairs({ false, true }) do
    local state, target, source = boot()
    local f = target.ax.AXFocusedUIElement
    f.AXSelectedTextRange.length = 2
    state.reserve()
    replace(f, "続")
    state.activate(source)
    if cancel then state.toggle() else state.copy() end
    state.activate(target)
    state.drain()
    state.finished()
    test.equal(cancel and "🍏続後尾" or "🍏中続後尾", f.text)
    test.equal(0, f.AXSelectedTextRange.length)
  end
end)

test.test("ピン確認の前後どちらで追記して消しても、持ち帰りと取り消しができる", function()
  for _, early in ipairs({ true, false }) do
    for _, cancel in ipairs({ true, false }) do
      local state, target, source = boot()
      local f = target.ax.AXFocusedUIElement
      state.toggle()
      if not early then state.drain() end
      replace(f, "続🍎")
      state.drain()
      f.AXSelectedTextRange = { location = 4, length = 3 }
      replace(f, "")
      state.activate(source)
      if cancel then state.toggle() else state.copy() end
      state.activate(target)
      state.drain()
      state.finished()
      test.equal(cancel and "🍏後尾" or "🍏中後尾", f.text)
      test.equal(0, #state.alerts)
    end
  end
end)

test.test("案内文が消える欄や段落間の空行で、確認前の追記を消しても持ち帰れる", function()
  for _, example in ipairs({
    { before = "入力してください", initial = 9, at = 0, marked = "📍", count = 2, result = "中" },
    { before = "一行目\n三行目", initial = 7, at = 3, marked = "一行目📍三行目", count = 10, result = "一行目中三行目" },
  }) do
    local state, target, source = boot()
    local f = target.ax.AXFocusedUIElement
    f.text, f.AXNumberOfCharacters = example.before, example.initial
    f.AXSelectedTextRange.location = example.at
    state.toggle()
    f.text, f.AXNumberOfCharacters = example.marked, example.count
    replace(f, "続")
    state.drain()
    f.AXSelectedTextRange = { location = example.at + 2, length = 1 }
    replace(f, "")
    state.activate(source)
    state.copy()
    state.activate(target)
    state.drain()
    state.finished()
    test.equal(example.result, f.text)
  end
end)

test.test("自分で戻って追記しても予約が続き、次の持ち帰りか明示的な取り消しで終わる", function()
  for _, cancel in ipairs({ true, false }) do
    local state, target, source = boot()
    local f = target.ax.AXFocusedUIElement
    state.depart()
    state.activate(target)
    state.drain()
    test.equal(true, state.key.enabled)
    test.equal(0, #state.keyStrokes)
    test.equal("🍏📍後尾", f.text)
    replace(f, "続き")
    if cancel then
      state.toggle()
    else
      state.activate(source)
      state.copy()
      state.activate(target)
    end
    state.drain()
    state.finished()
    test.equal(cancel and "🍏続き後尾" or "🍏中続き後尾", f.text)
    expectKeys(state, cancel and "shift+right delete" or "cmd+c shift+right cmd+v")
  end
end)

test.test("予約中の追記と違い、自動復帰が始まってから本文が増えたときは貼らない", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  state.reserve()
  replace(f, "続き")
  state.activate(source)
  state.copy()
  replace(f, "変更")
  state.activate(target)
  state.drain()
  state.finished()
  test.equal(1, #state.keyStrokes)
  test.equal("🍏📍続き変更後尾", f.text)
end)

test.test("文字数が取得できない入力欄でも、追記後はピン以外を消さない", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  f.AXNumberOfCharacters, f.AXSelectedTextRange.length = nil, 2
  state.reserve()
  replace(f, "続き")
  state.activate(source)
  state.copy()
  state.activate(target)
  state.drain()
  state.finished()
  test.equal("🍏中続き後尾", f.text)
end)

test.test("元から隣にあったピンが削除したピンの位置に繰り上がっても置き換えない", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  f.text = "🍏📍"
  state.reserve()
  f.AXSelectedTextRange = { location = 2, length = 2 }
  replace(f, "")
  state.activate(source)
  state.copy()
  state.activate(target)
  state.drain()
  state.finished()
  test.equal("🍏📍", f.text)
  test.equal(1, #state.keyStrokes)
end)

test.test("選択していた文章は予約時にも持ち帰ったときにも残す", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  f.AXSelectedTextRange.length = 1
  state.depart()
  test.equal("🍏📍後尾", f.text)
  state.copy()
  state.activate(target)
  state.drain()
  test.equal("🍏中後尾", f.text)
  state.finished()
end)

test.test("段落末や範囲選択の先頭でピンを置換・削除しても、次の段落を巻き込まない", function()
  for _, selected in ipairs({ 0, 1, 2 }) do
    for _, cancel in ipairs({ false, true }) do
      local state, target = boot()
      local f = target.ax.AXFocusedUIElement
      f.text = "🍏後尾次"
      f.AXNumberOfCharacters = 6 -- AX の総文字数だけが「尾」と「次」の間の改行を含む。
      f.AXSelectedTextRange = { location = 4 - selected, length = selected }
      state.depart()
      f.paragraphEnd = 6
      if cancel then state.toggle() else state.copy() end
      state.activate(target)
      state.drain()
      if cancel then
        state.drain()
        test.equal("🍏後尾次", f.text)
        test.equal(4 - selected, f.AXSelectedTextRange.location)
        test.equal(0, f.AXSelectedTextRange.length)
        test.truthy(not f.spansBreak)
      else
        test.equal(({ [0] = "🍏後尾中次", "🍏後中尾次", "🍏中後尾次" })[selected], f.text)
      end
      state.finished()
      test.equal(0, #state.alerts)
    end
  end
end)

test.test("Shift+→ の反映を待ち、選択がずれるか反映されなければ貼り付けない", function()
  for _, mode in ipairs({ "delay", "ignore", "overshoot", "interrupt" }) do
    local state, target = boot()
    local f = target.ax.AXFocusedUIElement
    state.depart()
    state.copy()
    f.deferArrow = mode == "delay"
    f.ignoreArrow = mode == "ignore"
    state.activate(target)
    state.tick()
    test.equal(2, f.AXSelectedTextRange.location)
    test.equal(0, f.AXSelectedTextRange.length)
    state.tick()
    expectKeys(state, "cmd+c shift+right")
    if mode == "delay" then
      state.drain()
      expectKeys(state, "cmd+c shift+right")
      f.arrow()
    elseif mode == "overshoot" then
      f.AXSelectedTextRange.length = 3
    elseif mode == "interrupt" then
      test.equal(false, state.eventtaps[#state.eventtaps]:send("keyDown"))
    end
    state.drain()
    state.tick(2)
    state.finished()
    expectKeys(state, mode == "delay" and "cmd+c shift+right cmd+v" or "cmd+c shift+right")
    test.equal(mode == "delay" and "🍏中後尾" or "🍏📍後尾", f.text)
    test.equal(0, f.AXSelectedTextRange.length)
  end
end)

test.test("AX で先頭に戻れない欄でも、先頭のピンだけを選んで置換・削除する", function()
  for _, text in ipairs({ "", "続き" }) do
    for _, cancel in ipairs({ true, false }) do
      local state, target, source = boot()
      local f = target.ax.AXFocusedUIElement
      f.text, f.AXNumberOfCharacters, f.ignoreStart = "", 0, true
      f.AXSelectedTextRange.location = 0
      state.reserve()
      replace(f, text)
      state.activate(source)
      if cancel then state.toggle() else state.copy() end
      state.activate(target)
      state.drain()
      state.tick(2)
      state.finished()
      test.equal((cancel and "" or "中") .. text, f.text)
      expectKeys(state, cancel and "left shift+right delete" or "cmd+c left shift+right cmd+v")
    end
  end
end)

test.test("先頭のピンだけの段落から次の段落に移っても改行を残す", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  f.text, f.AXNumberOfCharacters = "次", 2
  f.AXSelectedTextRange.location = 0
  f.ignoreStart = true
  state.reserve()
  f.paragraphEnd, f.dropLeft = 2, true
  f.AXSelectedTextRange.location = 3
  replace(f, "追記")
  state.activate(source)
  state.copy()
  state.activate(target)
  state.drain()
  state.tick()
  state.tick(2)
  state.finished()
  test.equal("中次追記", f.text)
end)

test.test("以前からあるピンは両側にあっても変更しない", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  f.text = "📍📍"
  state.depart()
  test.equal("📍📍📍", f.text)
  state.copy()
  state.activate(target)
  state.drain()
  test.equal("📍中📍", f.text)
  state.finished()
end)

test.test("移動前も移動後も時間制限がなく、コピー以外の変更や寄り道で予約は動かない", function()
  local state, target, source, other = boot("alt+u")
  state.reserve()
  state.tick(180)
  test.equal(target, state.frontmostApplication)
  test.equal(0, #state.launchedApps)
  test.equal(0, source.focused.focusCount)
  for _, tap in ipairs(state.eventtaps) do test.equal(false, tap.started) end
  test.equal(3, #state.hotkeys, "予約してもキーを増やさない")
  test.equal(true, state.hotkeys[2].enabled, "予約中もアプリ切り替えを使える")
  state.hotkeys[2].pressedFn()
  test.equal(1, other.focused.focusCount)
  state.activate(other)
  state.pasteboardChangeCount = 10
  state.tick(180)
  state.activate(source)
  test.equal(1, #state.menubars)
  test.contains(state.menubars[1].title, "⌥U")
  test.equal(0, #state.keyStrokes)
  state.copy()
  state.activate(target)
  state.drain()
  test.equal(target, state.keyStrokes[3].application)
  state.finished()
end)

test.test("入力反映の遅い欄もピンは一度だけ入力し、範囲の反映を確認してから貼る", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  state.deferPin = true
  state.reserve()
  state.tick(0.15)
  state.insert()
  state.tick()
  state.activate(source)
  state.copy()
  f.deferSelection = true
  state.activate(target)
  state.drain()
  test.equal(1, #state.keyStrokes)
  test.equal("down,up", table.concat(state.pinEvents, ","))
  f.apply()
  state.drain()
  test.equal("🍏中後尾", f.text)
  state.finished()
end)

test.test("ピンが入力されなかったとき、既存のピンだけを見て成功としない", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  f.text = "🍏📍"
  state.deferPin = true
  state.reserve()
  state.tick(2)
  state.finished()
  test.equal("🍏📍", f.text)
  test.equal(0, #state.keyStrokes)
end)

test.test("入力欄の確認中にセキュア入力へ変わったらピンを送らない", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  local read = f.attributeValue
  function f:attributeValue(name)
    if name == "AXNumberOfCharacters" then state.secure = true end
    return read(self, name)
  end
  state.reserve()
  test.equal(0, #state.pinEvents)
  state.finished()
end)

test.test("範囲選択からの予約中に追記しても、ピンだけを持ち帰りの対象にする", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  f.AXSelectedTextRange.length = 1
  state.toggle()
  replace(f, "追加")
  state.tick()
  state.activate(source)
  state.copy()
  state.activate(target)
  state.drain()
  state.finished()
  test.equal("🍏中追加後尾", f.text)
end)

test.test("ピンの入力前に取り消しても、元から選択していたピンを消さない", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  f.text, f.AXSelectedTextRange.length = "🍏📍", 2
  f.ignoreSelection = true
  state.toggle()
  state.toggle()
  state.drain()
  test.equal("🍏📍", f.text)
  test.equal(0, #state.keyStrokes)
  state.finished()
end)

test.test("ピンの入力直後に取り消しても、反映を待って今回のピンだけを削除する", function()
  local state, target = boot()
  state.deferPin = true
  state.toggle()
  state.toggle()
  state.insert()
  state.drain()
  test.equal("🍏後尾", target.ax.AXFocusedUIElement.text)
  test.equal("down,up", table.concat(state.pinEvents, ","))
  state.finished()
end)

test.test("ピンの反映が遅れても移動先で押した最初の Cmd+C を取りこぼさない", function()
  local state, target, source = boot()
  state.deferPin = true
  state.toggle()
  state.activate(source)
  state.take()
  state.insert()
  state.drain()
  test.equal(1, #state.keyStrokes)
  test.equal(source, state.keyStrokes[1].application)
  state.pasteboardChangeCount = 1
  state.tick()
  state.activate(target)
  state.drain()
  test.equal("🍏中後尾", target.ax.AXFocusedUIElement.text)
  state.finished()
end)

test.test("カーソルだけが移動しても、移動先には貼らずにピンを選び直す", function()
  local state, target = boot()
  state.depart()
  target.ax.AXFocusedUIElement.AXSelectedTextRange.location = 0
  state.copy()
  state.activate(target)
  state.drain()
  test.equal("🍏中後尾", target.ax.AXFocusedUIElement.text)
  state.finished()
end)

test.test("選択を解除できないときは、元の選択範囲にピンを上書きしない", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  f.AXSelectedTextRange.length, f.ignoreSelection = 1, true
  state.reserve()
  state.tick(2)
  test.equal("🍏後尾", f.text)
  test.equal(0, #state.pinEvents)
  test.equal(false, state.key.enabled)
end)

test.test("持ち帰るときはアプリの英数キーを送らず、予約時の入力ソースを優先する", function()
  local state, target, source = boot()
  require("modules.input_source").start({ writer = 0x66 })
  state.depart()
  state.inputSource = "eisu"
  state.copy()
  state.activate(target)
  state.drain()
  expectKeys(state, "cmd+c shift+right cmd+v")
  test.equal("v", state.keyStrokes[3].key)
  test.equal("kana", state.inputSource)
  state.finished()
  state.activate(source)
  state.activate(target)
  test.equal(0x66, state.keyStrokes[4].key)
end)

test.test("予約キーの再押下でピンだけを除去し、選択していた文章を残す", function()
  for _, away in ipairs({ false, true }) do
    local state, target = boot()
    local f = target.ax.AXFocusedUIElement
    f.AXSelectedTextRange.length = 1
    if away then state.depart() else state.reserve() end
    state.toggle()
    if away then state.activate(target) end
    state.drain()
    state.finished()
    test.equal("🍏後尾", f.text)
    expectKeys(state, "shift+right delete")
    test.equal(0, f.AXSelectedTextRange.length)
  end
end)

test.test("同じウィンドウの Cmd+C は通常のコピーだけを送り、予約は残す", function()
  local state, target = boot()
  state.reserve()
  state.activate(target)
  state.take()
  state.drain()
  test.equal(true, state.key.enabled)
  test.equal(1, #state.keyStrokes)
  test.equal("c", state.keyStrokes[1].key)
  test.equal(target, state.keyStrokes[1].application)
  state.reserve()
  state.finished()
end)

test.test("同じアプリの別ウィンドウで選んだものも、元のウィンドウに戻ってから貼る", function()
  local state, target, source = boot()
  state.reserve()
  local original = target.ax
  target.ax = source.ax
  state.take()
  state.tick()
  test.equal("c", state.keyStrokes[1].key)
  test.equal(target, state.keyStrokes[1].application)
  state.pasteboardChangeCount = 1
  state.tick()
  test.equal(1, target.focused.focusCount)
  state.tick()
  test.equal(1, #state.keyStrokes)
  target.ax = original
  state.drain()
  test.equal("v", state.keyStrokes[3].key)
  state.finished()
end)

test.test("同じアプリでキーを離す前にコピー元のウィンドウが変わったらコピーしない", function()
  local state, target, source = boot()
  state.reserve()
  local original = target.ax
  target.ax = source.ax
  state.take()
  target.ax = original
  state.tick()
  test.contains(state.alerts[1], "切り替わった")
  test.equal(0, #state.keyStrokes)
  state.finished()
end)

test.test("持ち帰りの途中で別のアプリを経由したら、元の入力欄が戻っても貼らない", function()
  for _, afterCopy in ipairs({ false, true }) do
    local state, target, source, other = boot()
    state.depart()
    if afterCopy then state.copy() else state.take() end
    state.activate(other)
    state.activate(afterCopy and target or source)
    state.tick()
    state.finished()
    test.equal(afterCopy and 1 or 0, #state.keyStrokes)
    test.contains(state.alerts[1], "切り替わった")
    test.equal(afterCopy, state.alerts[1]:find("コピー済み", 1, true) ~= nil)
  end
end)

test.test("持ち帰るキーの修飾キーが離れるまで待ち、連打してもコピーは1回", function()
  local state = boot()
  state.depart()
  state.mods = { ctrl = true }
  state.take()
  state.tick(1.3)
  state.take()
  test.equal(0, #state.keyStrokes)
  state.mods = {}
  state.tick()
  state.take()
  state.tick(1.2)
  test.equal(1, #state.keyStrokes)
  test.equal(true, state.key.enabled)
  state.tick(0.4)
  test.equal(1, #state.keyStrokes, "コピー失敗時に古い内容を貼らない")
  state.finished()
end)

test.test("持ち帰るキーを変更しても修飾キーを離した後にだけコピーし、1回貼り付ける", function()
  for _, modifier in ipairs({ "alt", "shift", "ctrl" }) do
    local state, target, source = boot(modifier .. "+u")
    state.depart()
    state.mods = { [modifier] = true }
    state.take()
    state.tick(0.3)
    test.equal(0, #state.keyStrokes, modifier .. " を押したままコピーしない")

    state.mods = {}
    state.tick()
    test.equal(1, #state.keyStrokes)
    test.equal(source, state.keyStrokes[1].application)
    test.equal("cmd", table.concat(state.keyStrokes[1].mods, "+"))
    test.equal("c", state.keyStrokes[1].key)
    state.pasteboardChangeCount = 1
    state.tick()
    state.activate(target)
    state.drain()
    state.finished()
    expectKeys(state, "cmd+c shift+right cmd+v")
    test.equal("🍏中後尾", target.ax.AXFocusedUIElement.text)
  end
end)

test.test("持ち帰り開始後に fn を押し続けると、コピーを送らず予約を解除する", function()
  local state, target = boot()
  state.depart()
  state.take()
  -- fn は Hotkey の一部ではなく、⌘C の後、実際にコピーを送る前に押す。
  state.mods = { fn = true }
  state.tick(0.1)
  test.equal(0, #state.keyStrokes)
  test.equal(true, state.key.enabled)
  state.tick(1.5)
  state.finished()
  test.equal(0, #state.keyStrokes)
  test.equal("🍏📍後尾", target.ax.AXFocusedUIElement.text)
  test.contains(state.alerts[1], "キーが押されたまま")
end)

test.test("復帰直後だけ取得できない入力欄と選択範囲は、期限内に戻れば貼り付ける", function()
  local state, target = boot()
  state.depart()
  state.copy()
  state.activate(target)
  local field = target.ax.AXFocusedUIElement
  target.ax.AXFocusedUIElement = nil
  state.tick(0.3)
  target.ax.AXFocusedUIElement = field
  local range = field.AXSelectedTextRange
  field.AXSelectedTextRange = nil
  state.tick(0.4)
  test.equal(1, #state.keyStrokes)
  field.AXSelectedTextRange = range
  state.drain()
  expectKeys(state, "cmd+c shift+right cmd+v")
  state.finished()
end)

test.test("入力欄や選択範囲を取得できない場所、パスワード欄、セキュア入力では予約しない", function()
  for _, change in ipairs({
    function(_, a) a.AXFocusedWindow = nil end,
    function(_, a) a.AXFocusedUIElement = nil end,
    function(_, _, f) f.AXSelectedTextRange = nil end,
    function(_, _, f) f.AXSelectedTextRange.location = -1 end,
    function(_, _, f) f.AXRole = "AXWindow" end,
    function(_, _, f) f.AXEnabled = false end,
    function(_, _, f) f.AXEditable = false end,
    function(_, _, f) f.readOnly = true end,
    function(_, _, f) f.noString = true end,
    function(_, _, f) f.AXSubrole = "AXSecureTextField" end,
    function(s) s.secure = true end,
  }) do
    local state, target, source = boot()
    change(state, target.ax, target.ax.AXFocusedUIElement)
    state.reserve()
    test.equal(false, state.key.enabled)
    test.equal(0, source.focused.focusCount)
    test.equal(0, #state.menubars)
    test.equal(0, #state.pinEvents)
    test.equal(1, #state.alerts)
  end
end)

test.test("持ち帰るキーを有効にできないときに予約マークを残さない", function()
  local state = boot()
  state.unavailableKeys.c = true
  state.reserve()
  test.equal(false, state.key.enabled)
  test.equal(0, state.applications.Source.focused.focusCount)
  test.equal(0, #state.menubars)
  test.equal(0, #state.pinEvents)
  test.contains(state.alerts[1], "有効にできません")
end)

test.test("メニューからの解除でコピーを送らず、明示した場合だけピンを残す", function()
  for _, action in ipairs({ "return", "stay" }) do
    local state, target = boot()
    state.depart()
    state.menubars[1].menu[action == "return" and 1 or 2].fn()
    if action ~= "stay" then state.activate(target) end
    state.drain()
    state.finished()
    test.equal(action == "return" and 1 or 0, target.focused.focusCount)
    test.equal(action == "stay" and "🍏📍後尾" or "🍏後尾", target.ax.AXFocusedUIElement.text)
    expectKeys(state, action == "stay" and "" or "shift+right delete")
  end
end)

test.test("解除前にピンが別の文字に変わっていたら削除しない", function()
  local state, target = boot()
  state.reserve()
  target.ax.AXFocusedUIElement.text = "🍏🍎後尾"
  state.reserve()
  state.tick(2)
  test.equal(0, #state.keyStrokes)
  test.equal("🍏🍎後尾", target.ax.AXFocusedUIElement.text)
  state.finished()
end)

test.test("画面ロック、スリープ、ユーザー切り替えで解除し、前回のコールバックは次回に影響しない", function()
  for event = 1, 3 do
    local state, target = boot()
    state.depart()
    state.take()
    local stale = state.timers[#state.timers].callback
    test.equal(true, state.sleep.active)
    state.sleep.callback(event)
    test.contains(state.alerts[1], "予約を解除")
    state.finished()
    state.activate(target)
    state.reserve()
    stale()
    state.menubars[1].menu[2].fn()
    test.equal(true, state.key.enabled)
    test.equal(false, state.menubars[2].deleted)
    test.equal(0, #state.keyStrokes)
  end
end)

test.test("元のウィンドウ・文書・入力欄・ピン・文字数のどれかが違えば貼らない", function()
  for _, change in ipairs({
    function(_, a) a.AXFocusedWindow = element({}) end,
    function(_, a) a.AXFocusedWindow.AXDocument = "file:///other" end,
    function(_, a) a.AXFocusedUIElement = element({ AXRole = "AXTextArea" }) end,
    function(_, _, f) f.text = "🍏🍎後尾" end,
    function(_, _, f) f.text = "🍏後尾📍" end,
    function(_, _, f) f.setFailure = true end,
    function(_, _, f) f.ignoreSelection = true end,
    function(_, _, f) f.AXNumberOfCharacters = 5 end,
    function(_, _, f) f.AXSubrole = "AXSecureTextField" end,
    function(s) s.secure = true end,
    function(s) s.pasteboardChangeCount = 2 end,
  }) do
    local state, target = boot()
    state.depart()
    state.copy()
    state.activate(target)
    change(state, target.ax, target.ax.AXFocusedUIElement)
    state.drain()
    state.tick(2)
    test.equal(1, #state.keyStrokes)
    state.finished()
  end
end)

test.test("コピー元がセキュア入力のときはコピーも送らない", function()
  for _, change in ipairs({
    function(s) s.secure = true end,
    function(_, _, b) b.ax.AXFocusedUIElement.AXSubrole = "AXSecureTextField" end,
  }) do
    local state, target, source = boot()
    state.depart()
    change(state, target, source)
    state.take()
    state.tick()
    test.contains(state.alerts[1], "📍")
    test.equal(0, #state.keyStrokes)
    state.finished()
  end
end)

test.test("予約先が消えてもユーザーの Cmd+C はコピー元だけに届く", function()
  for _, change in ipairs({
    function(_, a) a.quit = true end,
    function(_, a) a.ax.AXFocusedWindow.invalid = true end,
    function(_, a) a.ax.AXFocusedUIElement.invalid = true end,
  }) do
    local state, target, source = boot()
    state.depart()
    change(state, target, source)
    state.copy()
    test.equal(1, #state.keyStrokes)
    test.equal("c", state.keyStrokes[1].key)
    test.equal(0, target.focused.focusCount)
    state.finished()
  end
end)

test.test("空のままのコピーや非公開の項目を含むコピーでは戻らない", function()
  for _, types in ipairs({
    {}, { {} },
    { { "public.png" }, { "public.text", "org.nspasteboard.ConcealedType" } },
    { { "org.nspasteboard.TransientType" } },
    { { "org.nspasteboard.AutoGeneratedType" } },
  }) do
    local state, target = boot()
    state.contentTypes = types
    state.depart()
    state.copy()
    if not types[1] or #types[1] == 0 then
      test.equal(true, state.key.enabled)
      state.tick(2)
    else
      test.contains(state.alerts[1], "非公開")
    end
    test.equal(1, #state.keyStrokes)
    test.equal(0, target.focused.focusCount)
    state.finished()
  end
end)

test.test("前面が戻らないか入力欄が復帰しなければ、待機を打ち切って貼らない", function()
  for _, activated in ipairs({ true, false }) do
    local state, target = boot()
    state.depart()
    state.copy()
    if activated then state.activate(target) end
    target.ax.AXFocusedUIElement = nil
    state.tick(0.1)
    state.tick(1.5)
    state.finished()
    test.equal(1, #state.keyStrokes)
  end
end)

test.test("持ち帰りキーの連打やリピートは1回にまとめる。割り当てを変えても同じ", function()
  for _, chord in ipairs({ { "cmd+c", "c", "cmd" }, { "alt+u", "u", "alt" } }) do
    local state, target = boot(chord[1])
    state.depart()
    state.take()
    local tap = state.eventtaps[#state.eventtaps]
    test.equal(true, tap:send("keyDown", chord[2], { [chord[3]] = true }))
    state.tick()
    state.pasteboardChangeCount = 1
    state.tick()
    state.activate(target)
    test.equal(true, tap:send("keyDown", chord[2], { [chord[3]] = true }))
    state.drain()
    state.finished()
    expectKeys(state, "cmd+c shift+right cmd+v")
    test.equal("🍏中後尾", target.ax.AXFocusedUIElement.text)
  end
end)

test.test("取り消し中の Ctrl+V は1回にまとめ、同じ文字でも別の修飾キーなら通す", function()
  local state, target = boot()
  state.reserve()
  state.toggle()
  test.equal(true, state.eventtaps[#state.eventtaps]:send("keyDown", "v", { ctrl = true }))
  state.drain()
  state.finished()
  test.equal("🍏後尾", target.ax.AXFocusedUIElement.text)

  state = boot()
  state.depart()
  state.take()
  test.equal(false, state.eventtaps[#state.eventtaps]:send("keyDown", "c", { cmd = true, shift = true }))
  state.finished()
  test.equal(0, #state.keyStrokes)
end)

test.test("持ち帰りの途中で次の入力が来たら、その入力を通し自動貼り付けをやめる", function()
  for _, event in ipairs({ "keyDown", "leftMouseDown", "rightMouseDown", "otherMouseDown" }) do
    local state, target = boot()
    state.depart()
    state.copy()
    local tap = state.eventtaps[#state.eventtaps]
    test.equal(false, tap:send(event))
    test.contains(state.alerts[1], "操作")
    test.contains(state.alerts[1], "コピー済み")
    test.contains(state.alerts[1], "⌘V")
    state.activate(target)
    state.tick()
    test.equal(1, #state.keyStrokes)
    state.finished()
  end
end)

test.test("ピンの前に追記して別のピンが予約位置に来たら、どちらも置き換えない", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  f.text = "📍後尾"
  state.reserve()
  f.AXSelectedTextRange = { location = 0, length = 0 }
  replace(f, "あい")
  state.activate(source)
  state.copy()
  state.activate(target)
  state.drain()
  state.tick(2)
  state.finished()
  test.equal("あい📍📍後尾", f.text)
  test.equal(1, #state.keyStrokes)
end)

test.test("選択していた部分を同じ文字数で書き換えても、別の内容なら消さず再選択もしない", function()
  for _, cancel in ipairs({ true, false }) do
    local state, target, source = boot()
    local f = target.ax.AXFocusedUIElement
    f.AXSelectedTextRange.length = 2
    state.reserve()
    f.text = "🍏📍重要"
    state.activate(source)
    if cancel then state.toggle() else state.copy() end
    state.activate(target)
    state.drain()
    state.finished()
    test.equal(cancel and "🍏重要" or "🍏中重要", f.text)
    test.equal(0, f.AXSelectedTextRange.length)
  end
end)

test.test("取り消し後も、追記した位置やピンより前に動かしたカーソル位置を保つ", function()
  for _, pos in ipairs({ 0, 2, 4, 6, 8 }) do
    local state, target = boot()
    local f = target.ax.AXFocusedUIElement
    state.reserve()
    replace(f, "続き")
    f.AXSelectedTextRange = { location = pos, length = 0 }
    state.toggle()
    state.drain()
    state.finished()
    test.equal("🍏続き後尾", f.text)
    test.equal(pos < 4 and pos or pos - 2, f.AXSelectedTextRange.location)
    test.equal(0, f.AXSelectedTextRange.length)
  end
end)

test.test("別アプリに寄った後に予約アプリの別ウィンドウへ移っても持ち帰れる", function()
  local state, target, source = boot()
  local original = target.ax
  state.depart()
  target.ax = source.ax
  state.activate(target)
  state.drain()
  test.equal(true, state.key.enabled)
  state.take()
  state.tick()
  test.equal("c", state.keyStrokes[1].key)
  state.pasteboardChangeCount = 1
  state.tick()
  target.ax = original
  state.drain()
  state.finished()
  test.equal("🍏中後尾", original.AXFocusedUIElement.text)
end)

test.test("同じアプリの別ウィンドウからの取り消しでも、予約ウィンドウの復帰を待つ", function()
  local state, target, source = boot()
  local original = target.ax
  state.reserve()
  target.ax = source.ax
  state.toggle()
  state.tick()
  test.equal(0, #state.keyStrokes)
  target.ax = original
  state.drain()
  state.finished()
  test.equal("🍏後尾", original.AXFocusedUIElement.text)
  test.equal(0, #state.alerts)
end)

test.test("復帰直後に別の欄が前面になり、文字数とピンの取得が一時的に失敗しても待つ", function()
  local state, target, source = boot()
  state.depart()
  state.copy()
  state.activate(target)
  local f = target.ax.AXFocusedUIElement
  target.ax.AXFocusedUIElement = source.ax.AXFocusedUIElement
  state.tick()
  target.ax.AXFocusedUIElement = f
  f.AXNumberOfCharacters = nil
  state.tick()
  f.AXNumberOfCharacters, f.noString = 6, true
  state.tick()
  test.equal(1, #state.keyStrokes)
  f.noString = false
  state.drain()
  state.finished()
  test.equal("🍏中後尾", f.text)
end)

test.test("コピー元がフォーカス要素を公開しなくても Cmd+C は1回届く", function()
  local state, target, source = boot()
  state.depart()
  source.ax.AXFocusedUIElement = nil
  state.copy()
  state.activate(target)
  state.drain()
  state.finished()
  test.equal("🍏中後尾", target.ax.AXFocusedUIElement.text)
  expectKeys(state, "cmd+c shift+right cmd+v")
end)

test.test("クリップボードを一度空にしてから書き込む場合は、書き込みを待つ", function()
  local state, target = boot()
  state.depart()
  state.contentTypes = {}
  state.copy()
  test.equal(0, target.focused.focusCount)
  state.contentTypes = { {} }
  state.tick()
  test.equal(0, target.focused.focusCount)
  state.contentTypes = { { "public.utf8-plain-text" } }
  state.tick()
  test.equal(1, target.focused.focusCount)
  state.activate(target)
  state.drain()
  state.finished()
  test.equal("🍏中後尾", target.ax.AXFocusedUIElement.text)
end)

test.test("ピンを選択した直後に入力が割り込んでも、選択させた部分を上書きしない", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  f.AXSelectedTextRange.length = 2
  state.depart()
  state.copy()
  state.activate(target)
  state.tick()
  state.tick()
  test.equal(2, f.AXSelectedTextRange.length)
  test.equal(false, state.eventtaps[#state.eventtaps]:send("keyDown"))
  replace(f, "x")
  state.drain()
  state.finished()
  test.equal("🍏📍x後尾", f.text)
  expectKeys(state, "cmd+c shift+right")
end)

test.test("自動選択が遅れて反映されても、割り込み後に文字が選択されたままにならない", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  f.AXSelectedTextRange.length = 2
  state.depart()
  state.copy()
  f.deferSelection = true
  state.activate(target)
  state.tick()
  test.equal(false, state.eventtaps[#state.eventtaps]:send("keyDown"))
  f.apply()
  state.finished()
  test.equal(0, f.AXSelectedTextRange.length)
  test.equal("🍏📍後尾", f.text)
end)

test.test("貼り付け先への復帰を待つ間にコピー内容が変わったら、その時点で中止する", function()
  local state = boot()
  state.depart()
  state.copy()
  state.pasteboardChangeCount = state.pasteboardChangeCount + 1
  state.tick()
  test.contains(state.alerts[1], "コピー内容が変わったため")
  test.truthy(not state.alerts[1]:find("コピー済み"))
  test.truthy(not state.alerts[1]:find("⌘V"))
  test.equal(1, #state.keyStrokes)
  state.finished()
end)

test.test("貼り付け直前の AX 照合中にコピー内容が変わったら貼り付けない", function()
  local state, target = boot()
  state.depart()
  state.copy()
  state.activate(target)
  state.tick()
  state.tick()
  expectKeys(state, "cmd+c shift+right")
  local f = target.ax.AXFocusedUIElement
  local read = f.parameterizedAttributeValue
  function f:parameterizedAttributeValue(name, range)
    state.pasteboardChangeCount = state.pasteboardChangeCount + 1
    return read(self, name, range)
  end
  state.tick()
  state.finished()
  expectKeys(state, "cmd+c shift+right")
  test.equal(0, f.AXSelectedTextRange.length)
end)

test.test("ピンだけを選択した後も、貼り付け直前にピンを再確認する", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  f.AXSelectedTextRange.length = 2
  state.depart()
  state.copy()
  state.activate(target)
  state.tick()
  state.tick()
  test.equal(2, f.AXSelectedTextRange.length)
  f.text = "🍏🍎重要"
  state.drain()
  state.finished()
  expectKeys(state, "cmd+c shift+right")
  test.equal("🍏🍎重要", f.text)
  test.equal(0, f.AXSelectedTextRange.length)
  test.contains(state.alerts[1], "コピー済み")
  test.contains(state.alerts[1], "📍")
end)

test.test("コピー中に空の項目と非公開の項目が混在したら、内容の追加を待たずに中止する", function()
  local state, target = boot()
  state.contentTypes = { {}, { "org.nspasteboard.ConcealedType" } }
  state.depart()
  state.copy()
  state.finished()
  test.equal(1, #state.keyStrokes)
  test.equal(0, target.focused.focusCount)
end)

test.test("確認時に追記が変換中かカーソルが読めなくても、追記を短くできる", function()
  for _, mode in ipairs({ "ime", "unknown", "moved" }) do
    local state, target, source = boot()
    local f = target.ax.AXFocusedUIElement
    state.toggle()
    replace(f, "つづき")
    local typed = { location = 4, length = 3 }
    f.AXSelectedTextRange = typed
    if mode == "unknown" then f.AXSelectedTextRange = nil end
    if mode == "moved" then f.AXSelectedTextRange = { location = 0, length = 0 } end
    state.drain()
    f.AXSelectedTextRange = typed
    replace(f, "続き")
    state.activate(source)
    state.copy()
    state.activate(target)
    state.drain()
    state.finished()
    test.equal("🍏中続き後尾", f.text)
  end
end)

test.test("ピンの入力で選択中の文章が失われたら、予約を続けない", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  f.AXSelectedTextRange.length = 2
  state.deferPin = true
  state.toggle()
  f.AXSelectedTextRange = { location = 2, length = 2 }
  state.insert()
  state.drain()
  state.tick(2)
  state.finished()
  test.contains(state.alerts[1], "予約できませんでした")
  test.equal(0, #state.keyStrokes)
end)

test.test("持ち帰り中に予約キーを押し直したら、二重予約せずピンを消す", function()
  for _, phase in ipairs({ "pending", "returning", "selected" }) do
    local state, target = boot()
    state.depart()
    if phase == "pending" then
      state.take()
      state.tick()
    else
      state.copy()
    end
    if phase == "selected" then
      state.activate(target)
      state.tick()
      state.tick()
    end
    local tap = state.eventtaps[#state.eventtaps]
    test.truthy(tap:send("keyDown", "v", { ctrl = true }))
    test.truthy(tap:send("keyDown", "v", { ctrl = true }))
    state.activate(target)
    state.drain()
    state.finished()
    expectKeys(state, "cmd+c shift+right delete")
    test.equal("🍏後尾", target.ax.AXFocusedUIElement.text)
  end
end)

test.test("手動復帰後に本文が短くなった通知を受けたら、追記で文字数が戻っても古いピンに貼らない", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  f.text, f.AXNumberOfCharacters = "前文末📍後", 6
  f.AXSelectedTextRange.location = 1
  state.depart()
  state.activate(target)
  f.AXSelectedTextRange = { location = 1, length = 4 }
  replace(f, "")
  state.observer.changed()
  f.AXSelectedTextRange = { location = 4, length = 0 }
  replace(f, "追加した文")
  state.activate(source)
  state.copy()
  state.drain()
  state.finished()
  test.contains(state.alerts[1], "短く")
  test.equal("前📍後追加した文", f.text)
  expectKeys(state, "cmd+c")
end)

test.test("初回だけ AX のフォーカスを取得できなくても同じウィンドウで予約できる", function()
  local state, target = boot()
  local read = target.ax.attributeValue
  local first = true
  function target.ax:attributeValue(name)
    if name == "AXFocusedUIElement" and first then first = false; return nil end
    return read(self, name)
  end
  state.reserve()
  test.equal("🍏📍後尾", target.ax.AXFocusedUIElement.text)
  state.toggle()
  state.drain()
  state.finished()
end)

test.test("入力欄の一時的な応答遅れや変更通知の登録失敗でも、確認できたピンは持ち帰れる", function()
  local state, target, source = boot()
  local f = target.ax.AXFocusedUIElement
  f.noWatcher = true
  state.toggle()
  f.invalid = true
  state.tick()
  f.invalid = false
  state.drain()
  state.activate(source)
  state.copy()
  state.activate(target)
  state.drain()
  state.finished()
  test.equal("🍏中後尾", f.text)
end)

test.test("取り消し直後の入力では、カーソルの復元だけを中止する", function()
  local state, target = boot()
  local f = target.ax.AXFocusedUIElement
  state.reserve()
  replace(f, "続き")
  state.toggle()
  for _ = 1, 3 do state.tick() end
  test.equal("🍏続き後尾", f.text)
  test.equal(false, state.eventtaps[#state.eventtaps]:send("keyDown", "a"))
  state.finished()
  test.contains(state.alerts[1], "カーソルの復元")
  test.truthy(not state.alerts[1]:find("消してください"))
end)
