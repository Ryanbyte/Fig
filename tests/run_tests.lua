--- Test runner.
--
--   lua5.4 tests/run_tests.lua [--quick] [--filter text] [--list]
--
--   --quick        shallower perft depths and fewer search positions
--   --filter text  run only tests whose "group/name" contains `text`
--   --list         print test names and exit
--
-- Exit status is 0 when every selected test passes, 1 otherwise.

local script = (arg and arg[0]) or "tests/run_tests.lua"
local root = script:match("^(.*[/\\])tests[/\\][^/\\]*$") or "./"
package.path = root .. "src/?.lua;" .. root .. "?.lua;" .. package.path

local T = require("tests.framework")
T.root = root

local filter, list_only
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--quick" then T.options.quick = true
    elseif a == "--filter" then i = i + 1; filter = arg[i]
    elseif a == "--list" then list_only = true
    else io.stderr:write("unknown option: " .. tostring(a) .. "\n"); os.exit(2) end
    i = i + 1
  end
end

-- Test files, in the order they run. Each returns function(T).
local FILES = {
  { "fen",       "tests.rules.test_fen" },
  { "movegen",   "tests.rules.test_movegen" },
  { "notation",  "tests.rules.test_notation" },
  { "perft",     "tests.perft.test_perft" },
}
-- Optional files (added as the engine grows) are loaded only when present.
local OPTIONAL = {
  { "rules",     "tests.rules.test_rules" },
  { "eval",      "tests.search.test_eval" },
  { "see",       "tests.search.test_see" },
  { "search",    "tests.search.test_search" },
  { "native",    "tests.search.test_native" },
  { "book",      "tests.search.test_book" },
  { "egtb",      "tests.search.test_egtb" },
  { "uci",       "tests.protocol.test_uci" },
  { "tools",     "tests.tools.test_tools" },
}

local function load_group(group, modname, required)
  T.current_group = group
  local ok, reg = pcall(require, modname)
  if not ok then
    if required then error(reg) end
    if not tostring(reg):find("module '" .. modname .. "' not found", 1, true) then error(reg) end
    return
  end
  reg(T)
end

for _, f in ipairs(FILES) do load_group(f[1], f[2], true) end
for _, f in ipairs(OPTIONAL) do load_group(f[1], f[2], false) end

if list_only then T.list(filter); os.exit(0) end

print("Fig test suite" .. (T.options.quick and " (quick)" or ""))
local _, failed = T.run(filter)
os.exit(failed == 0 and 0 or 1)
