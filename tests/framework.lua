--- Minimal test framework (no external dependencies).
--
-- A test file returns function(T), which registers tests:
--
--   return function(T)
--     T.test("name", function() T.eq(1 + 1, 2) end)
--   end
--
-- Assertions raise an error on failure; the runner catches it, records the
-- failure and continues with the next test.

local T = {}

local tests = {}
T.options = { quick = false }

--- Register a test. `group` is set by the runner so --filter can match it.
function T.test(name, fn)
  tests[#tests + 1] = { name = name, fn = fn, group = T.current_group or "?" }
end

local function fmt(v)
  if type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end

function T.ok(cond, msg)
  if not cond then error(msg or "assertion failed", 2) end
end

function T.eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%sexpected %s, got %s", msg and (msg .. ": ") or "", fmt(expected), fmt(actual)), 2)
  end
end

function T.neq(actual, unexpected, msg)
  if actual == unexpected then
    error(string.format("%sdid not expect %s", msg and (msg .. ": ") or "", fmt(unexpected)), 2)
  end
end

--- Mark the running test as skipped (counted separately from passes).
function T.skip(reason)
  error({ skip = reason or "skipped" }, 0)
end

--- Assert that fn() raises an error.
function T.raises(fn, msg)
  local ok = pcall(fn)
  if ok then error(msg or "expected an error", 2) end
end

--- Run all registered tests whose "group/name" contains `filter` (plain text).
-- @return passed, failed, list of failure descriptions
function T.run(filter, out)
  out = out or io.stdout
  local passed, failed, skipped, failures = 0, 0, 0, {}
  local t_all = os.clock()
  for _, t in ipairs(tests) do
    local full = t.group .. "/" .. t.name
    if not filter or full:find(filter, 1, true) then
      local t0 = os.clock()
      local ok, err = xpcall(t.fn, function(e)
        if type(e) == "table" and e.skip then return e end
        return debug.traceback(tostring(e), 2)
      end)
      local dt = os.clock() - t0
      if not ok and type(err) == "table" then
        skipped = skipped + 1
        out:write(string.format("  SKIP  %-58s (%s)\n", full, err.skip))
      elseif ok then
        passed = passed + 1
        out:write(string.format("  PASS  %-58s %6.2fs\n", full, dt))
      else
        failed = failed + 1
        failures[#failures + 1] = full .. "\n" .. err
        out:write(string.format("  FAIL  %-58s %6.2fs\n", full, dt))
        out:write("        " .. tostring(err):gsub("\n", "\n        ") .. "\n")
      end
      out:flush()
    end
  end
  out:write(string.format("\n%d passed, %d failed, %d skipped  (%.1fs)\n", passed, failed, skipped, os.clock() - t_all))
  return passed, failed, failures, skipped
end

function T.list(filter, out)
  out = out or io.stdout
  for _, t in ipairs(tests) do
    local full = t.group .. "/" .. t.name
    if not filter or full:find(filter, 1, true) then out:write(full .. "\n") end
  end
end

return T
