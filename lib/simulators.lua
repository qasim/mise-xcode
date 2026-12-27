-- Apple's list of the simulators xcodebuild can download.
--
-- Xcode 27 only finds a simulator whose entry says which Macs it is for, which
-- entries older than iOS 26 don't, so it refuses ones it supports. For those,
-- the plugin gives it a copy of the list with that filled in. xcodebuild still
-- downloads the simulator from Apple, checks it and installs it.

local command = require("command")
local json = require("json")
local system = require("system")
local util = require("util")

local simulators = {}

local list_url = "https://devimages-cdn.apple.com/downloads/xcode/simulators/index2.dvtdownloadableindex"

-- The first Xcode that needs architectures.
local first_strict_xcode = 27

-- Returns the entry of a released simulator with a version such as "17.5", or
-- of any with a build such as "21F79", and its place in the list. Betas have
-- the version of their release.
local function find_entry(list, sdk, version)
  for index, entry in ipairs(list.downloadables) do
    local simulator = entry.simulatorVersion
    if entry.platform == "com.apple.platform." .. sdk and simulator ~= nil then
      local name = tostring(entry.name):lower()
      local released = not name:find("beta", 1, true) and not name:find("candidate", 1, true)
      if simulator.buildUpdate == version or (released and util.same_version(simulator.version, version)) then
        return entry, index
      end
    end
  end
  return nil
end

-- Returns how to name a limit when the version is past it, or nil. Apple
-- writes "26 or earlier" as "26.99.0", and "13.3 or earlier" as "13.3.99".
local function limit_passed(version, limit)
  if version == nil or limit == nil or not util.version_is_newer(version, limit) then
    return nil
  end
  return (limit:gsub("%.99.*$", ""))
end

local function macos_version()
  local ok, version = pcall(command.output, { system.sw_vers, "-productVersion" }, { timeout = 10 })
  return ok and util.trim(version) or nil
end

local function file_url(path)
  return "file://"
    .. path:gsub("[^%w/%._~-]", function(character)
      return string.format("%%%02X", character:byte())
    end)
end

-- Looks up a simulator in Apple's list before xcodebuild downloads it, by SDK
-- name, -downloadPlatform name, and version or build. Returns nil when there is
-- nothing to add to what xcodebuild does by itself, including when the list
-- can't be read. Else returns either:
--
--   needs     what it needs, such as "Xcode 26 or earlier", which this Mac
--             isn't
--
-- or how to download it:
--
--   words     xcodebuild's arguments, with the build no other simulator has
--   variable  the environment variable that has xcodebuild read a copy of the
--             list in which it finds the simulator
--   folder    a folder to remove afterwards
function simulators.look_up(sdk, platform, version, xcode_version)
  local xcode_number = tostring(xcode_version):match("^[%d%.]+")
  if (tonumber(tostring(xcode_version):match("^%d+")) or 0) < first_strict_xcode then
    return nil
  end

  local folder = nil
  local ok, found = pcall(function()
    folder = util.trim(command.output({ system.mktemp, "-d", "-t", "mise-xcode" }, { timeout = 10 }))
    local path = folder .. "/simulators.plist"
    command.output({ system.curl, "-fsSL", "--max-time", "30", "-o", path, list_url }, { timeout = 40, quiet = true })
    local list = json.decode(command.output({ system.plutil, "-convert", "json", "-o", "-", path }, { timeout = 10 }))
    local entry, index = find_entry(list, sdk, version)
    if entry == nil then
      return nil
    end

    local limits = entry.hostRequirements or {}
    local newest_xcode = limit_passed(xcode_number, limits.maxXcodeVersion)
    local newest_macos = limits.maxHostVersion and limit_passed(macos_version(), limits.maxHostVersion)
    if newest_xcode ~= nil then
      return { needs = "Xcode " .. newest_xcode .. " or earlier" }
    elseif newest_macos then
      return { needs = "macOS " .. newest_macos .. " or earlier" }
    elseif entry.architectures ~= nil then
      return nil
    end

    -- Simulators from before entries had architectures run on every Mac.
    command.output({
      system.plutil,
      "-insert",
      "downloadables." .. (index - 1) .. ".architectures",
      "-json",
      '["arm64","x86_64"]',
      path,
    }, { timeout = 10 })
    local build = entry.simulatorVersion.buildUpdate
    return {
      words = { "-downloadPlatform", platform, "-buildVersion", build, "-architectureVariant", "universal" },
      variable = "DVTDownloadableIndex=" .. file_url(path),
      folder = folder,
    }
  end)

  found = ok and found or nil
  if folder ~= nil and (found == nil or found.folder == nil) then
    simulators.remove(folder)
  end
  return found
end

function simulators.remove(folder)
  command.succeeds({ "rm", "-rf", folder }, { timeout = 10 })
end

return simulators
