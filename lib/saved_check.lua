-- Remembers that a check of what is installed passed, so mise can check again
-- on every `mise exec` without waiting for Apple's tools.
--
-- What is saved is where Apple's tools said each simulator and component is.
-- The result holds for a day, while those files and the Xcode that was checked
-- are still the same ones.

local command = require("command")
local system = require("system")
local util = require("util")

local saved_check = {}

local lasts = 24 * 60 * 60

-- Identifies the files at some paths, one line each: a deleted file makes this
-- nil, and a replaced one changes its line.
local function identify(paths)
  local words = { system.stat, "-f", "%m %N" }
  for _, path in ipairs(paths) do
    table.insert(words, path)
  end
  local ok, output = pcall(command.output, words, { timeout = 10, quiet = true })
  return ok and util.trim(output) or nil
end

local function folder()
  return util.cache_dir() .. "/xcode-checks"
end

-- Each version and set of options has its own file, so projects that ask for
-- different simulators don't replace each other's.
local function file_for(version, request)
  return folder() .. "/" .. (version .. " " .. request):gsub("[^%w@.]+", "-")
end

-- Returns whether a check of this Xcode for the same request passed and still
-- holds.
function saved_check.holds(version, developer_dir, request)
  local file = io.open(file_for(version, request), "r")
  if file == nil then
    return false
  end
  local content = file:read("*a") or ""
  file:close()

  local time, checked, files = content:match("^(%d+)\n([^\n]*)\n(.+)$")
  if checked ~= developer_dir .. " " .. request then
    return false
  end
  local age = os.time() - tonumber(time)
  if age < 0 or age > lasts then
    return false
  end
  local paths = {}
  for _, line in ipairs(util.split_lines(files)) do
    table.insert(paths, line:match("^%d+ (.+)$"))
  end
  return #paths > 0 and identify(paths) == files
end

-- Saves that a check passed, given the paths of what it found. When it can't
-- be saved, the next check asks Apple's tools again.
function saved_check.save(version, developer_dir, request, found)
  local paths = { (developer_dir:gsub("/Developer$", "")) .. "/version.plist" }
  for _, path in ipairs(found) do
    table.insert(paths, path)
  end
  local files = identify(paths)
  if files == nil or not command.succeeds({ "mkdir", "-p", folder() }, { timeout = 10, quiet = true }) then
    return
  end
  local file = io.open(file_for(version, request), "w")
  if file ~= nil then
    file:write(os.time() .. "\n" .. developer_dir .. " " .. request .. "\n" .. files)
    file:close()
  end
end

return saved_check
