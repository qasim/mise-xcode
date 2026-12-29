-- A fake Mac for running the plugin's hooks in tests.
--
-- The plugin reaches the outside world only through mise's modules (cmd, file,
-- http, json) and a few Lua functions (print, io.open, io.popen, os.execute,
-- os.getenv, os.time). This replaces them with a world described in a test: the Xcode apps
-- on disk, the selected one, the releases qasim/Xcode lists, and what xcodes
-- knows.
-- Shell commands are understood as far as the plugin uses them; any other
-- command fails the test, so a new command has to be modeled on purpose.
--
-- `transcript` records what the plugin did to the outside world, as "$ ..."
-- lines, and what it told the user, as "> ..." lines. Questions it asked,
-- such as whether a file exists, are not recorded: they are how the plugin
-- works, not what it does.

local json = require("support.json")

local mac = {}

-- Where qasim/Xcode publishes its list of releases.
mac.releases_url = "https://raw.githubusercontent.com/qasim/Xcode/main/releases.json"

-- mise's modules, which the fake Mac provides.
local mise_modules = { "cmd", "file", "http", "json" }
local originals = {
  print = print,
  popen = io.popen,
  open = io.open,
  execute = os.execute,
  getenv = os.getenv,
  time = os.time,
}

local exit_marker = "__mise_xcode_exit_"

-- Where macOS keeps the user's temporary files.
local temporary_folder = "/var/folders/xx/T/"

-- Shell words --------------------------------------------------------------

-- Splits a command at a separator such as " && " or " | ", outside quotes.
local function split_top(command, separator)
  local parts, start, index, quote = {}, 1, 1, nil
  while index <= #command do
    local character = command:sub(index, index)
    if quote ~= nil then
      if character == quote then
        quote = nil
      elseif character == "\\" and quote == '"' then
        index = index + 1
      end
    elseif character == "'" or character == '"' then
      quote = character
    elseif character == "\\" then
      index = index + 1
    elseif command:sub(index, index + #separator - 1) == separator then
      table.insert(parts, command:sub(start, index - 1))
      start = index + #separator
      index = start - 1
    end
    index = index + 1
  end
  table.insert(parts, command:sub(start))
  return parts
end

-- Splits a simple command into its words, removing quotes and redirections.
local function words(command)
  local result, current, has_word, index, quote = {}, {}, false, 1, nil
  local function finish()
    if has_word then
      local word = table.concat(current)
      if not word:match("^%d*[<>]") then
        table.insert(result, word)
      end
    end
    current, has_word = {}, false
  end
  while index <= #command do
    local character = command:sub(index, index)
    if quote == "'" then
      if character == "'" then
        quote = nil
      else
        table.insert(current, character)
      end
    elseif quote == '"' then
      if character == '"' then
        quote = nil
      elseif character == "\\" then
        index = index + 1
        table.insert(current, command:sub(index, index))
      else
        table.insert(current, character)
      end
    elseif character == "'" or character == '"' then
      quote, has_word = character, true
    elseif character == "\\" then
      index = index + 1
      table.insert(current, command:sub(index, index))
      has_word = true
    elseif character:match("%s") then
      finish()
    else
      table.insert(current, character)
      has_word = true
    end
    index = index + 1
  end
  finish()
  return result
end

-- Writes words back as one line for the transcript, quoting those with spaces.
local function line(list)
  local shown = {}
  for _, word in ipairs(list) do
    table.insert(shown, word:find("%s") and string.format("%q", word) or word)
  end
  return table.concat(shown, " ")
end

-- The world ----------------------------------------------------------------

local World = {}
World.__index = World

-- Describes a Mac. Every field is optional:
--   releases  the releases qasim/Xcode lists, newest first, each as
--             "27.2.0+27B52" or { version, build, date, url }
--   apps      Xcode apps by path: { build = "27B52", set_up = true,
--             team = "59GAB85EFG", gatekeeper = true, indexed = true,
--             sdks = { iphoneos = { version = "27.2", runtime = "23C54" } },
--             components = { metalToolchain = { build = "17C48" } } }
--             An SDK names the simulator runtime it uses; a component is
--             missing until `installed = true` or it's downloaded. `status`
--             is what xcodebuild reports for it instead. Until an app is set
--             up, its tools fail. For Device Support, `update` is where
--             Apple's update for this Xcode is: "available", "downloaded" or
--             "installed", or nil when there is none.
--   runtimes  simulator runtimes installed on the Mac:
--             { platform = "iOS", version = "27.2", build = "23C54" }, with
--             `state` when it isn't "Ready"
--   simulators  Apple's list of simulators to download, which is empty and
--             not needed to download one if not given:
--             { platform = "iOS", version = "17.5", build = "21F79" }, with
--             `name` when it isn't a release's, `architectures` such as
--             '["arm64"]' when the list has them, and `max_xcode` and
--             `max_macos` for the last ones it is for. false when it can't be
--             downloaded.
--   macos     the version of macOS (default "27.0")
--   prints    what xcodebuild and simctl print instead when asked what is
--             installed, by command, such as
--             { ["simctl runtime list"] = "not JSON" }, or false to fail
--   read_only folders the user can't write to
--   selected  the app xcode-select points at
--   xcodes    nil when xcodes is missing and mise cannot install it, else:
--             on_path   whether `xcodes` is on PATH (default true); when it
--                       isn't, `mise exec` installs it
--             saved     the releases in xcodes' saved list: { name, build }
--             current   what xcodereleases.com lists now, which `xcodes update`
--                       saves (defaults to saved)
--             apple     releases in Apple's list: { name, build }
--             signed_in whether xcodes has a session (default true)
--             broken    whether the `xcodes` on PATH fails, as a mise shim
--                       without a selected version does
--             Each release may set `file` (its archive's name),
--             `downloads` (the build the archive really holds), `team`
--             (who signed it), `signature = "broken"` (changed after it
--             was signed) and `fails = true` (its download fails).
--   terminal    whether someone can answer prompts (default false)
--   sudo_cached whether sudo would run without asking (default true)
--   sudo_fails  whether what sudo runs fails (default false)
--   stream      whether mise has cmd.stream (default true)
--   os          the system mise reports, such as "linux" (default "darwin")
--   env         environment variables
--   files       file contents by path, for file.read and io.open
--   now         the time, in seconds
--   http        response bodies by URL, for http.get
function mac.new(description)
  description = description or {}
  local world = setmetatable({
    transcript = {},
    -- Count cmd.exec calls including read-only queries omitted from the transcript.
    exec_count = 0,
    apps = {},
    paths = {},
    archives = {},
    selected = description.selected,
    xcodes = description.xcodes,
    terminal = description.terminal or false,
    sudo_cached = description.sudo_cached ~= false,
    sudo_fails = description.sudo_fails or false,
    stream = description.stream ~= false,
    files = description.files or {},
    http = description.http or {},
    env = description.env or {},
    home = "/Users/me",
    os = description.os or "darwin",
    now = description.now or 1000000,
  }, World)
  world:publish(description.releases or {})
  world.env.HOME = world.env.HOME or world.home
  world.env.MISE_CACHE_DIR = world.env.MISE_CACHE_DIR or "/cache"
  for path, app in pairs(description.apps or {}) do
    world.apps[path] = {
      build = app.build,
      set_up = app.set_up ~= false,
      team = app.team or "59GAB85EFG",
      gatekeeper = app.gatekeeper ~= false,
      indexed = app.indexed ~= false,
      identifier = app.identifier or "com.apple.dt.Xcode",
      sdks = app.sdks or {},
      components = app.components or {},
    }
  end
  world.runtimes = description.runtimes or {}
  world.simulators = description.simulators
  world.macos = description.macos or "27.0"
  world.lists = {}
  world.prints = description.prints or {}
  world.read_only = {}
  for _, folder in ipairs(description.read_only or {}) do
    world.read_only[folder] = true
  end
  for path, kind in pairs(description.paths or {}) do
    world.paths[path] = kind
  end
  if world.xcodes ~= nil then
    world.xcodes.saved = world.xcodes.saved or {}
    world.xcodes.current = world.xcodes.current or world.xcodes.saved
    world.xcodes.apple = world.xcodes.apple or {}
    world.xcodes.signed_in = world.xcodes.signed_in ~= false
    world.xcodes.on_path = world.xcodes.on_path ~= false
    world.xcodes.list_from = "xcodereleases"
  end
  world:install()
  return world
end

-- Serves releases.json, as qasim/Xcode publishes it.
function World:publish(releases)
  local entries = {}
  for _, release in ipairs(releases) do
    if type(release) == "string" then
      local version, build = release:match("^(.+)%+(.+)$")
      release = { version = version, build = build }
    end
    table.insert(
      entries,
      string.format(
        '{"version": "%s", "build": "%s", "date": "%s", "url": "%s"}',
        release.version,
        release.build,
        release.date or "2026-01-01",
        release.url or ("https://download.developer.apple.com/Developer_Tools/Xcode_" .. release.version .. ".xip")
      )
    )
  end
  self.http[mac.releases_url] = "[" .. table.concat(entries, ", ") .. "]"
end

function World:record(text)
  table.insert(self.transcript, text)
end

-- Paths ----------------------------------------------------------------------

function World:exists(path)
  if self.paths[path] ~= nil or self.apps[path] ~= nil or self.archives[path] ~= nil then
    return true
  end
  local app, bundle = self:app_for(path)
  if app ~= nil and path == bundle .. "/Contents/Developer" then
    return true
  end
  if app ~= nil and path == bundle .. "/Contents/version.plist" then
    return true
  end
  for _, runtime in ipairs(self.runtimes) do
    if path == self:runtime_path(runtime) then
      return true
    end
  end
  for _, other in pairs(self.apps) do
    local toolchain = other.components and other.components.metalToolchain
    if toolchain ~= nil and toolchain.installed and path == self:toolchain_path(toolchain) then
      return true
    end
  end
  local prefix = path .. "/"
  for _, list in ipairs({ self.paths, self.apps, self.archives }) do
    for key in pairs(list) do
      if key:sub(1, #prefix) == prefix then
        return true
      end
    end
  end
  return false
end

-- Where macOS keeps simulator runtimes and Metal toolchains.
function World:runtime_path(runtime)
  return "/Library/Developer/CoreSimulator/Images/" .. runtime.build .. ".dmg"
end

function World:toolchain_path(toolchain)
  return "/System/Library/AssetsV2/com_apple_MobileAsset_MetalToolchain/" .. toolchain.build .. ".asset/AssetData"
end

function World:children(directory)
  local names, seen, prefix = {}, {}, directory .. "/"
  for _, list in ipairs({ self.paths, self.apps, self.archives }) do
    for key in pairs(list) do
      if key:sub(1, #prefix) == prefix then
        local name = key:sub(#prefix + 1):match("^[^/]+")
        if not seen[name] then
          seen[name] = true
          table.insert(names, name)
        end
      end
    end
  end
  table.sort(names)
  return names
end

-- Removes a path and everything in it. Returns whether anything was there.
function World:remove(path)
  local removed, prefix = false, path .. "/"
  for _, list in ipairs({ self.paths, self.apps, self.archives }) do
    for key in pairs(list) do
      if key == path or key:sub(1, #prefix) == prefix then
        list[key] = nil
        removed = true
      end
    end
  end
  return removed
end

function World:move(from, to)
  local prefix = from .. "/"
  for _, list in ipairs({ self.paths, self.apps, self.archives }) do
    local moved = {}
    for key, value in pairs(list) do
      if key == from then
        moved[to] = value
        list[key] = nil
      elseif key:sub(1, #prefix) == prefix then
        moved[to .. key:sub(#from + 1)] = value
        list[key] = nil
      end
    end
    for key, value in pairs(moved) do
      list[key] = value
    end
  end
end

-- The app a developer directory or bundle path belongs to.
function World:app_for(path)
  local bundle = tostring(path or ""):match("^(.*%.app)") or path
  return self.apps[bundle], bundle
end

-- Commands -------------------------------------------------------------------

-- Runs a command line. Returns its output and exit code.
function World:run(command, mode)
  mode = mode or {}

  local inner = command:match("^if %((.*)%) 2>&1; then code=0; else code=%$%?; fi; printf ")
  if inner ~= nil then
    local output, code = self:run(inner, mode)
    return output .. "\n" .. exit_marker .. code, 0
  end

  local pipeline = command:match("^/bin/bash %-o pipefail %-c (.*)$")
  if pipeline ~= nil then
    local parts = split_top(words(pipeline)[1], " | ")
    -- The last part is lib/progress.pl, which passes the exit code on.
    return self:run(parts[1], mode)
  end

  local commands = split_top(command, " && ")
  local output, code = "", 0
  local cwd = nil
  for _, simple in ipairs(commands) do
    output, code, cwd = self:simple(words(simple), mode, cwd)
    if code ~= 0 then
      break
    end
  end
  return output, code
end

local function ok(output)
  return output or "", 0
end

local function failed(code)
  return "", code or 1
end

-- Runs one command given as words. Returns its output, exit code and the
-- working directory for the commands after it.
function World:simple(argv, mode, cwd)
  local env = {}
  while argv[1] ~= nil and argv[1]:match("^[%a_]+=") do
    local name, value = argv[1]:match("^([%a_]+)=(.*)$")
    env[name] = value
    table.remove(argv, 1)
  end
  local program = argv[1]

  if program == "cd" then
    return "", 0, argv[2]
  elseif program == "test" then
    local flag, path = argv[2], argv[3]
    local results = {
      ["-e"] = function()
        return self:exists(path)
      end,
      ["-d"] = function()
        return self:exists(path) and type(self.paths[path]) ~= "table" and self.archives[path] == nil
      end,
      ["-L"] = function()
        return type(self.paths[path]) == "table"
      end,
      ["-x"] = function()
        return path == "/usr/bin/archiveutil"
      end,
      ["-w"] = function()
        return not self.read_only[path]
      end,
      ["-t"] = function()
        return self.terminal
      end,
    }
    return "", results[flag]() and 0 or 1, cwd
  elseif program == "readlink" then
    local link = self.paths[argv[2]]
    if type(link) ~= "table" then
      return "", 1, cwd
    end
    return link.target .. "\n", 0, cwd
  elseif program == "mkdir" then
    if not self:exists(argv[3]) then
      self.paths[argv[3]] = "dir"
    end
    return "", 0, cwd
  elseif program == "rm" then
    for index = 3, #argv do
      -- Temporary folders are the plugin's own business.
      local temporary = argv[index]:find(temporary_folder, 1, true) == 1
      if self:remove(argv[index]) and argv[2] == "-rf" and not temporary then
        self:record("$ rm -rf " .. argv[index])
      end
    end
    return "", 0, cwd
  elseif program == "rmdir" then
    self:remove(argv[2])
    return "", 0, cwd
  elseif program == "ln" then
    -- Given a folder that exists, ln puts the link inside it.
    local link = argv[4]
    if self:exists(link) and type(self.paths[link]) ~= "table" then
      link = link .. "/" .. argv[3]:match("[^/]+$")
    end
    self.paths[link] = { target = argv[3] }
    self:record("$ ln -s " .. argv[3] .. " " .. argv[4])
    return "", 0, cwd
  elseif program == "mv" then
    if not self:exists(argv[2]) then
      return "", 1, cwd
    end
    self:move(argv[2], argv[3])
    self:record("$ mv " .. argv[2] .. " " .. argv[3])
    return "", 0, cwd
  elseif program == "ls" then
    if not self:exists(argv[3]) then
      return "", 1, cwd
    end
    return table.concat(self:children(argv[3]), "\n"), 0, cwd
  elseif program == "/usr/bin/stat" then
    -- stat -f FORMAT <path...> prints a line for each path, and fails when
    -- one doesn't exist. Another Xcode's version.plist has another time.
    local lines = {}
    for index = 4, #argv do
      if not self:exists(argv[index]) then
        return table.concat(lines, "\n"), 1, cwd
      end
      local app = argv[index]:match("/version%.plist$") and self:app_for(argv[index])
      local modified = app and app.build:gsub("%a", string.byte) or "1700000000"
      table.insert(lines, (argv[3]:gsub("%%(%a)", { m = modified, N = argv[index] })))
    end
    return table.concat(lines, "\n") .. "\n", 0, cwd
  elseif program == "/usr/bin/id" then
    -- id -P prints the account as passwd lists it.
    return "me:********:501:20::0:0:Me:" .. self.home .. ":/bin/zsh\n", 0, cwd
  elseif program == "touch" then
    return "", 0, cwd
  elseif program == "/usr/bin/getconf" then
    return "/var/folders/xx/C/\n", 0, cwd
  elseif program == "/usr/bin/sw_vers" then
    return (argv[2] == "-productVersion" and self.macos or "25A354") .. "\n", 0, cwd
  elseif program == "/usr/bin/mktemp" then
    -- mktemp -d -t PREFIX makes a folder in the user's temporary folder.
    local folder = temporary_folder .. argv[4] .. ".Ab1"
    self.paths[folder] = "dir"
    return folder .. "\n", 0, cwd
  elseif program == "/usr/bin/curl" then
    if self.simulators == false then
      return "", 6, cwd
    end
    local path = argv[6]
    self.lists[path] = {}
    for index, simulator in ipairs(self.simulators or {}) do
      local copy = {}
      for key, value in pairs(simulator) do
        copy[key] = value
      end
      self.lists[path][index] = copy
    end
    self.paths[path] = "file"
    return "", 0, cwd
  elseif program == "/usr/bin/plutil" then
    return self:plutil(argv, cwd)
  elseif program == "/usr/bin/env" then
    local inner = {}
    for index = 2, #argv do
      table.insert(inner, argv[index])
    end
    return self:simple(inner, mode, cwd)
  elseif program == "/usr/bin/xcode-select" then
    if self.selected == nil then
      return "", 1, cwd
    end
    return self.selected .. "/Contents/Developer\n", 0, cwd
  elseif program == "/usr/libexec/PlistBuddy" then
    local app = self:app_for(argv[4])
    if app == nil then
      return "", 1, cwd
    end
    if argv[3]:find("ProductBuildVersion", 1, true) then
      return app.build .. "\n", 0, cwd
    end
    return app.identifier .. "\n", 0, cwd
  elseif program == "/usr/bin/mdfind" then
    local found = {}
    for path, app in pairs(self.apps) do
      if app.indexed and (argv[3] == "/" or path:sub(1, #argv[3] + 1) == argv[3] .. "/") then
        table.insert(found, path)
      end
    end
    table.sort(found)
    return table.concat(found, "\n"), 0, cwd
  elseif program == "command" then
    if self.xcodes == nil or not self.xcodes.on_path then
      return "", 1, cwd
    end
    return "/opt/xcodes\n", 0, cwd
  elseif program == "/opt/xcodes" then
    if self.xcodes.broken then
      return "", 1, cwd
    end
    return self:xcodes_command(argv, mode, cwd)
  elseif program == "mise" then
    return self:mise(argv, cwd)
  elseif program:match("^/mise/installs/xcodes/[^/]+/xcodes$") then
    return self:xcodes_command(argv, mode, cwd)
  elseif program == "/usr/bin/script" then
    -- script -q /dev/null <command...> runs the command in a pseudo-terminal.
    local inner = {}
    for index = 4, #argv do
      table.insert(inner, argv[index])
    end
    return self:simple(inner, mode, cwd)
  elseif program == "/usr/bin/xip" then
    return self:expand(argv[3], cwd, "xip --expand")
  elseif program == "/usr/bin/archiveutil" then
    return self:expand(argv[3], cwd, "archiveutil extractXcodeAEA")
  elseif program == "/usr/bin/codesign" then
    local app = self:app_for(argv[#argv])
    if argv[2] == "--verify" then
      -- Checks the signature against a requirement such as
      -- '=anchor apple and identifier "com.apple.dt.Xcode"'.
      local requirement = argv[#argv - 1]
      local identifier = requirement:match('identifier "([^"]+)"')
      local apple = app.team == "59GAB85EFG" or not requirement:find("anchor apple", 1, true)
      local valid = app.signature == "valid" and apple and identifier == app.identifier
      return "", valid and 0 or 3, cwd
    end
  elseif program == "/usr/sbin/spctl" then
    local app = self:app_for(argv[#argv])
    return "", app.gatekeeper and 0 or 3, cwd
  elseif program == "/usr/bin/xcodebuild" then
    return self:xcodebuild(argv, env, cwd)
  elseif program == "/usr/bin/xcrun" then
    return self:simctl(argv, env, cwd)
  elseif program == "/usr/bin/sudo" then
    return self:sudo(argv, mode, cwd)
  end

  error("The fake Mac does not know this command: " .. line(argv), 0)
end

-- Simulator platforms by the name simctl gives them, and their SDK names.
local simulators = {
  iOS = { identifier = "com.apple.platform.iphonesimulator", sdk = "iphoneos" },
  watchOS = { identifier = "com.apple.platform.watchsimulator", sdk = "watchos" },
  tvOS = { identifier = "com.apple.platform.appletvsimulator", sdk = "appletvos" },
  visionOS = { identifier = "com.apple.platform.xrsimulator", sdk = "xros" },
}

-- plutil on a copy of Apple's list of simulators: -convert json -o - prints
-- it, and -insert <place in the list> -json <value> changes it.
function World:plutil(argv, cwd)
  local list = self.lists[argv[#argv]]
  if argv[2] == "-insert" then
    local index = argv[3]:match("^downloadables%.(%d+)%.architectures$")
    list[index + 1].architectures = argv[5]
    return "", 0, cwd
  end
  local entries = {}
  for _, simulator in ipairs(list) do
    local limits = {}
    if simulator.max_xcode ~= nil then
      table.insert(limits, '"maxXcodeVersion": "' .. simulator.max_xcode .. '"')
    end
    if simulator.max_macos ~= nil then
      table.insert(limits, '"maxHostVersion": "' .. simulator.max_macos .. '"')
    end
    table.insert(
      entries,
      string.format(
        '{"name": "%s", "platform": "com.apple.platform.%s", "simulatorVersion": {"version": "%s", "buildUpdate": "%s"}%s%s}',
        simulator.name or (simulator.platform .. " " .. simulator.version .. " Simulator Runtime"),
        simulators[simulator.platform].sdk,
        simulator.version,
        simulator.build,
        #limits > 0 and (', "hostRequirements": {' .. table.concat(limits, ", ") .. "}") or "",
        simulator.architectures and (', "architectures": ' .. simulator.architectures) or ""
      )
    )
  end
  return '{"downloadables": [' .. table.concat(entries, ", ") .. "]}", 0, cwd
end

-- The temporary files that are still there.
function World:temporary_files()
  local left = {}
  for path in pairs(self.paths) do
    if path:find(temporary_folder, 1, true) == 1 then
      table.insert(left, path)
    end
  end
  return left
end

-- What `xcodebuild -downloadPlatform` finds in Apple's list, or in the list
-- DVTDownloadableIndex names. Xcode 27 looks for an entry with the
-- architectures it wants, which are arm64 alone unless it's told otherwise,
-- so it never finds one without any.
function World:downloadable(app, platform, version, variant, list_url)
  local list = self.simulators
  if list_url ~= nil then
    local path = list_url:gsub("^file://", ""):gsub("%%(%x%x)", function(code)
      return string.char(tonumber(code, 16))
    end)
    list = self.lists[path]
  end
  local wanted = variant == "universal" and '["arm64","x86_64"]' or '["arm64"]'
  for _, simulator in ipairs(list) do
    if
      simulator.platform == platform
      and (simulator.version == version or simulator.build == version)
      and (tonumber(app.build:match("^%d+")) < 27 or simulator.architectures == wanted)
    then
      return simulator
    end
  end
  return nil
end

-- xcodebuild: whether Xcode is set up, its components, and downloads.
function World:xcodebuild(argv, env, cwd)
  local app = self:app_for(env.DEVELOPER_DIR)
  local flag = argv[2]
  if flag == "-checkFirstLaunchStatus" then
    return "", (app and app.set_up) and 0 or 69, cwd
  elseif flag == "-showComponent" then
    if not app.set_up then
      return "", 69, cwd
    end
    local printed = self.prints["xcodebuild -showComponent"]
    if printed ~= nil then
      return printed or "", printed and 0 or 1, cwd
    end
    local component = app.components[argv[3]]
    if component == nil then
      -- "Unknown component type"
      return "", 70, cwd
    end
    if argv[3] == "deviceSupport" then
      if component.update == "available" then
        -- xcodebuild crashes looking for a package that isn't downloaded.
        return "Fatal error: 'try!' expression unexpectedly raised an error: Error Domain=NSCocoaErrorDomain Code=260 "
          .. '"The file “XcodeSystemResources.pkg” couldn’t be opened because there is no such file."',
          133,
          cwd
      end
      local status = component.status
        or (component.update == "installed" and "Up-to-date")
        or (component.update == "downloaded" and "Downloaded and will install on next xcode launch, or with `xcodebuild -runFirstLaunch -checkForNewerComponents`")
        or "No updates"
      return string.format('{"forXcodeVersion": "%s", "status": "%s"}', app.build, status), 0, cwd
    end
    local status = component.status or (component.installed and "installed" or "uninstalled")
    local path = component.installed and string.format(', "assetPath": "%s"', self:toolchain_path(component)) or ""
    return string.format('{"status": "%s", "buildVersion": "%s"%s}', status, component.build, path), 0, cwd
  elseif flag == "-downloadComponent" then
    self:record("$ xcodebuild -downloadComponent " .. argv[3])
    local component = app.components[argv[3]]
    if argv[3] == "deviceSupport" then
      -- It's a package that needs an administrator, so it's only downloaded.
      -- A Mac that already has what is in it needs nothing more.
      component.update = component.on_disk and "installed" or "downloaded"
    else
      component.installed, component.status = true, nil
    end
    return "", 0, cwd
  elseif flag == "-downloadPlatform" then
    local shown = { "xcodebuild" }
    for index = 2, #argv do
      table.insert(shown, argv[index])
    end
    self:record("$ " .. line(shown))
    -- Without -buildVersion, the runtime this Xcode's SDK uses.
    local version, build = argv[5], nil
    if version ~= nil and self.simulators then
      local simulator = self:downloadable(app, argv[3], version, argv[7], env.DVTDownloadableIndex)
      if simulator == nil then
        return argv[3] .. " " .. version .. " is not available for download.\n", 1, cwd
      end
      version, build = simulator.version, simulator.build
    end
    for sdk_name, sdk in pairs(app.sdks) do
      if sdk_name == simulators[argv[3]].sdk and version == nil then
        version, build = sdk.version, sdk.runtime
      end
    end
    table.insert(self.runtimes, { platform = argv[3], version = version, build = build or ("runtime-" .. version) })
    return "", 0, cwd
  end
  error("The fake Mac does not know this xcodebuild command: " .. line(argv), 0)
end

-- xcrun simctl runtime list -j, and match list -j.
function World:simctl(argv, env, cwd)
  local app = self:app_for(env.DEVELOPER_DIR)
  if not app.set_up then
    return "", 69, cwd
  end
  local printed = self.prints["simctl runtime " .. (argv[4] == "match" and "match list" or argv[4])]
  if printed ~= nil then
    return printed or "", printed and 0 or 1, cwd
  end
  local entries = {}
  if argv[4] == "list" then
    for index, runtime in ipairs(self.runtimes) do
      table.insert(
        entries,
        string.format(
          '"runtime-%d": {"platformIdentifier": "%s", "version": "%s", "build": "%s", "state": "%s", "path": "%s"}',
          index,
          simulators[runtime.platform].identifier,
          runtime.version,
          runtime.build,
          runtime.state or "Ready",
          self:runtime_path(runtime)
        )
      )
    end
  elseif argv[4] == "match" then
    for sdk_name, sdk in pairs(app.sdks) do
      table.insert(
        entries,
        string.format(
          '"%s%s": {"sdkVersion": "%s", "chosenRuntimeBuild": "%s"}',
          sdk_name,
          sdk.version,
          sdk.version,
          sdk.runtime
        )
      )
    end
  else
    error("The fake Mac does not know this simctl command: " .. line(argv), 0)
  end
  return "{" .. table.concat(entries, ", ") .. "}", 0, cwd
end

-- Unpacks an archive into the working directory, as xip and archiveutil do.
function World:expand(archive, cwd, tool)
  local contents = self.archives[archive]
  if contents == nil then
    return "", 1, cwd
  end
  self:record("$ " .. tool .. " " .. archive)
  self.apps[cwd .. "/Xcode.app"] = {
    build = contents.build,
    set_up = false,
    team = contents.team or "59GAB85EFG",
    gatekeeper = contents.gatekeeper ~= false,
    indexed = false,
    identifier = "com.apple.dt.Xcode",
    signature = contents.signature or "valid",
  }
  return "", 0, cwd
end

-- Runs a command as root. Scripts are recorded command by command. HOME is
-- the user's, but xcodebuild uses root's own home folder.
function World:sudo(argv, mode, cwd)
  if argv[2] == "-n" and argv[3] == "true" then
    return "", self.sudo_cached and 0 or 1, cwd
  end
  local asks = argv[2] ~= "-n"
  if (asks and not (mode.interactive and self.terminal)) or (not asks and not self.sudo_cached) then
    return "", 1, cwd
  end
  local script = argv[#argv]
  if self.sudo_fails then
    return "", 1, cwd
  end
  local package = script:match("/usr/sbin/installer' '%-pkg' '([^']+)' '%-target' '/'")
  if package ~= nil then
    local build = package:match("^" .. self.home .. "/Library/Developer/Packages/([^/]+)/XcodeSystemResources%.pkg$")
    self:record("$ sudo installer -pkg " .. package .. " -target /")
    for _, app in pairs(self.apps) do
      local support = app.components and app.components.deviceSupport
      if app.build == build and support ~= nil and support.update == "downloaded" then
        support.update = "installed"
        return "", 0, cwd
      end
    end
    return "installer: Error the package path specified was invalid", 1, cwd
  end
  local developer_dir = script:match("DEVELOPER_DIR=([^']+)'")
  for _, part in ipairs(split_top(script, "; ")) do
    local command = words(part)
    if command[1] ~= "set" then
      while command[1] == "/usr/bin/env" or command[1]:match("^[%u_]+=") do
        table.remove(command, 1)
      end
      command[1] = command[1]:match("[^/]+$")
      self:record("$ sudo " .. line(command))
    end
  end
  local app = self:app_for(developer_dir)
  if app ~= nil then
    app.set_up = true
  end
  return "", 0, cwd
end

-- mise exec xcodes@VERSION -- sh -c 'command -v xcodes': installs that
-- version if it is missing, without adding it to any config, then prints its
-- path. Without xcodes to install, such as offline or with auto_install off,
-- it fails.
function World:mise(argv, cwd)
  local tool, version = (argv[3] or ""):match("^([%w_-]+)@(.+)$")
  local known = argv[2] == "exec"
    and tool == "xcodes"
    and argv[4] == "--"
    and argv[5] == "sh"
    and argv[6] == "-c"
    and argv[7] == "command -v xcodes"
  if not known then
    error("The fake Mac does not know this mise command: " .. line(argv), 0)
  end
  if self.xcodes == nil then
    return "", 1, cwd
  end
  if self.xcodes.mise_version ~= version then
    self:record("$ mise exec xcodes@" .. version)
    self.xcodes.mise_version = version
  end
  return "/mise/installs/xcodes/" .. version .. "/xcodes\n", 0, cwd
end

-- xcodes: its saved list, `update`, and `download`.
function World:xcodes_command(argv, mode, cwd)
  local xcodes = self.xcodes
  local subcommand = argv[2]
  if subcommand == "version" then
    return "", 0, cwd
  elseif subcommand == "list" then
    local lines = {}
    if xcodes.list_from == "apple" then
      for _, release in ipairs(xcodes.apple) do
        table.insert(lines, release.name)
      end
    else
      for _, release in ipairs(xcodes.saved) do
        table.insert(lines, release.name .. " (" .. release.build .. ")")
      end
    end
    return table.concat(lines, "\n"), 0, cwd
  elseif subcommand == "update" then
    self:record("$ xcodes update")
    xcodes.saved = xcodes.current
    xcodes.list_from = "xcodereleases"
    return "", 0, cwd
  elseif subcommand == "download" then
    local shown = { "xcodes" }
    local name, directory, from_apple = argv[3], nil, false
    for index = 2, #argv do
      if argv[index] ~= "--no-color" then
        table.insert(shown, argv[index])
      end
      if argv[index] == "--directory" then
        directory = argv[index + 1]
      elseif argv[index] == "--data-source" and argv[index + 1] == "apple" then
        from_apple = true
      end
    end
    self:record("$ " .. line(shown))
    if from_apple then
      -- xcodes keeps one list, which Apple's replaces.
      xcodes.list_from = "apple"
    end
    -- With --use-fastlane-auth, xcodes signs in with fastlane's session.
    local fastlane = false
    for _, word in ipairs(argv) do
      fastlane = fastlane or (word == "--use-fastlane-auth" and self.env.FASTLANE_SESSION ~= nil)
    end
    if not xcodes.signed_in and not fastlane then
      if not (mode.interactive and self.terminal) then
        -- lib/progress.pl stops a download that asks for a sign-in with 75.
        return "", 75, cwd
      end
      self:record("(signs in to Apple)")
      xcodes.signed_in = true
    end
    local release = nil
    for _, candidate in ipairs(from_apple and xcodes.apple or xcodes.saved) do
      if candidate.name == name then
        release = candidate
      end
    end
    if release == nil or release.fails then
      return "", 1, cwd
    end
    local archive = directory .. "/" .. (release.file or ("Xcode-" .. name:gsub(" ", "_") .. ".xip"))
    self.archives[archive] =
      { build = release.downloads or release.build, team = release.team, signature = release.signature }
    return "", 0, cwd
  end
  error("The fake Mac does not know this xcodes command: " .. line(argv), 0)
end

-- Installing the fakes --------------------------------------------------------

function World:install()
  local world = self
  package.path = "lib/?.lua;tests/?.lua;" .. package.path:gsub("lib/%?%.lua;tests/%?%.lua;", "")
  -- Every test starts with the plugin's modules loaded fresh, so nothing one
  -- test did can carry into the next.
  for _, name in ipairs(mise_modules) do
    package.loaded[name] = nil
    package.preload[name] = nil
  end
  for name in pairs(package.loaded) do
    local file = originals.open("lib/" .. name .. ".lua")
    if file ~= nil then
      file:close()
      package.loaded[name] = nil
    end
  end

  package.preload.cmd = function()
    local cmd = {}
    function cmd.exec(command)
      world.exec_count = world.exec_count + 1
      local output, code = world:run(command, {})
      if code ~= 0 then
        error("command failed with " .. code .. ": " .. command, 0)
      end
      return output
    end
    if world.stream then
      function cmd.stream(command)
        local _, code = world:run(command, { interactive = true })
        return code
      end
    end
    return cmd
  end
  package.preload.file = function()
    return {
      read = function(path)
        local content = world.files[path]
        if content == nil then
          error("no such file: " .. path, 0)
        end
        return content
      end,
    }
  end
  package.preload.http = function()
    return {
      get = function(options)
        -- mise's http functions pause the hook while the request runs. Lua 5.1
        -- can't pause inside pcall, so neither can the plugin's requests.
        if coroutine.running() ~= nil then
          coroutine.yield()
        end
        local body = world.http[options.url]
        if body == nil then
          return { status_code = 404, body = "" }
        end
        return { status_code = 200, body = body }
      end,
    }
  end
  package.preload.json = function()
    return json
  end

  print = function(...)
    local parts = {}
    for index = 1, select("#", ...) do
      table.insert(parts, tostring(select(index, ...)))
    end
    world:record("> " .. table.concat(parts, "\t"))
  end
  io.popen = function(command)
    local body = command:gsub("; printf '\\n" .. exit_marker .. "%%s\\n' %$%?$", "")
    local output, code = world:run(body, {})
    local lines = {}
    for text in (output .. "\n" .. exit_marker .. code):gmatch("[^\n]+") do
      table.insert(lines, text)
    end
    local index = 0
    return {
      lines = function()
        return function()
          index = index + 1
          return lines[index]
        end
      end,
      close = function() end,
    }
  end
  os.execute = function(command)
    local _, code = world:run(command, { interactive = true })
    return code
  end
  os.getenv = function(name)
    return world.env[name]
  end
  os.time = function()
    return world.now
  end
  io.open = function(path, mode)
    if mode ~= "w" then
      local content = world.files[path]
      if content == nil then
        return nil, path .. ": No such file or directory"
      end
      return {
        read = function()
          return content
        end,
        close = function() end,
      }
    end
    local folder = path:match("^(.*)/[^/]+$")
    if world.read_only[folder] or not world:exists(folder) then
      return nil, path .. ": No such file or directory"
    end
    world.files[path] = ""
    return {
      write = function(_, text)
        world.files[path] = world.files[path] .. text
      end,
      close = function() end,
    }
  end

  RUNTIME = { osType = world.os, archType = "arm64", pluginDirPath = "/plugins/xcode" }
end

-- Puts back what install() replaced. The runner calls this after each test.
function mac.restore()
  print, io.popen, io.open = originals.print, originals.popen, originals.open
  os.execute, os.getenv, os.time = originals.execute, originals.getenv, originals.time
  RUNTIME, PLUGIN = nil, nil
end

local hook_files = {
  Available = "available",
  EnvKeys = "env_keys",
  MiseInstallSatisfied = "mise_install_satisfied",
  ParseLegacyFile = "parse_legacy_file",
  PostInstall = "post_install",
  PreInstall = "pre_install",
}

-- Runs a hook the way mise does: load its file, then call it with a context,
-- in a coroutine that mise's http functions pause.
function World:hook(name, ctx)
  PLUGIN = { name = "xcode" }
  dofile("hooks/" .. hook_files[name] .. ".lua")
  local running = coroutine.create(function()
    return PLUGIN[name](PLUGIN, ctx or {})
  end)
  while true do
    local results = { coroutine.resume(running) }
    if not results[1] then
      error(results[2], 0)
    end
    if coroutine.status(running) == "dead" then
      return unpack(results, 2)
    end
  end
end

-- Loads one of the plugin's modules against this world.
function World:module(name)
  return require(name)
end

return mac
