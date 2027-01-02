package.path = "./?.lua;./?/init.lua;" .. package.path

-- 指定したファイルを実行する。指定しなければ tests/*_test.lua をすべて実行する。
local quiet = arg[1] == "--quiet"
if quiet then table.remove(arg, 1) end
local testFiles = {}
if arg[1] then
  testFiles = { table.unpack(arg) }
else
  local listing = assert(io.popen("ls tests/*_test.lua"))
  for file in listing:lines() do table.insert(testFiles, file) end
  assert(listing:close())
end

for _, file in ipairs(testFiles) do
  dofile(file)
end

local test = require("tests.test_helper")
assert(#test.cases > 0, "実行対象のテストがありません")
if not test.run(quiet) then os.exit(1) end
