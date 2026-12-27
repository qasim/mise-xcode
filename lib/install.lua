-- Installs a missing Xcode and prepares installed ones for command-line use.
--
-- Downloading is delegated to xcodes (https://github.com/XcodesOrg/xcodes), so
-- its saved Apple ID session is reused. Everything after
-- the download (unpacking, verification, first-launch setup and extra
-- components) is handled here.

local command = require("command")
local json = require("json")
local simulators = require("simulators")
local system = require("system")
local util = require("util")

local trim, split_lines = util.trim, util.split_lines

local install = {}

-- Xcode is signed by Apple as com.apple.dt.Xcode.
local xcode_requirement = '=anchor apple and identifier "com.apple.dt.Xcode"'

-- Tells the user what is happening during steps that take a while.
local function say(message)
  print(message)
end

-- Numbers the steps of an install, such as "(2/5) ", so people can see how
-- far along it is. Every planned step gets a number, even one that turns out
-- to be done already.
function install.new_steps(total)
  return { current = 0, total = total }
end

local function next_step(steps)
  steps.current = steps.current + 1
  return "(" .. steps.current .. "/" .. steps.total .. ") "
end

local function this_step(steps)
  return "(" .. steps.current .. "/" .. steps.total .. ") "
end

-- Tool options may arrive as booleans, strings, lists or newline-joined strings.
local function option_list(value)
  local result = {}
  if type(value) == "table" then
    for _, item in ipairs(value) do
      for _, part in ipairs(option_list(item)) do
        table.insert(result, part)
      end
    end
  elseif value ~= nil then
    for part in tostring(value):gmatch("[^,%s]+") do
      table.insert(result, part)
    end
  end
  return result
end

function install.option_enabled(value, default)
  if value == nil then
    return default
  end
  if type(value) == "boolean" then
    return value
  end
  local normalized = trim(value):lower()
  return not (normalized == "false" or normalized == "0" or normalized == "no" or normalized == "off")
end

-- A command run with DEVELOPER_DIR set to the given Xcode, and another
-- environment variable, such as "NAME=value", if given.
local function with_developer_dir(developer_dir, words, variable)
  local result = { "/usr/bin/env", "DEVELOPER_DIR=" .. developer_dir }
  if variable ~= nil then
    table.insert(result, variable)
  end
  for _, word in ipairs(words) do
    table.insert(result, word)
  end
  return result
end

-- Downloads are kept in mise's cache folder, so `mise cache clear` removes leftovers.
local function cache_directory(build)
  return util.cache_dir() .. "/xcode-downloads/" .. build
end

-- The last line a command prints, or nil if it fails.
local function last_line(words, timeout)
  local ok, output = pcall(command.output, words, { timeout = timeout, quiet = true })
  if not ok then
    return nil
  end
  local lines = split_lines(output)
  return lines[#lines]
end

-- A mise shim without a selected version exists on PATH but cannot run.
local function runs(path)
  return path ~= nil and path ~= "" and command.succeeds({ path, "version" }, { timeout = 30 })
end

-- Returns the path of a working xcodes executable, or nil. Without one on
-- PATH, mise installs xcodes without adding it to any config, as it does for
-- `mise exec`.
function install.xcodes_path()
  local path = last_line({ "command", "-v", "xcodes" }, 10)
  if runs(path) then
    return path
  end
  path = last_line({ "mise", "exec", "xcodes@latest", "--", "sh", "-c", "command -v xcodes" }, 300)
  if runs(path) then
    return path
  end
  return nil
end

-- xcodes names releases after Apple ("27.0 Beta 3"), not semver, so the
-- release is looked up by its build number instead of translating versions.
local function xcodes_name_for_build(xcodes_path, build)
  local output = command.output({ xcodes_path, "list", "--no-color" }, { timeout = 120 })
  for _, line in ipairs(split_lines(output)) do
    local name, line_build = line:match("^(.-)%s+%(([%w]+)%)")
    if name ~= nil and line_build == build then
      return trim(name)
    end
  end
  return nil
end

-- Refreshes the list xcodes keeps from xcodereleases.com, which needs no
-- sign-in. Returns whether it worked.
local function update_xcodes_list(xcodes_path)
  return command.succeeds({ xcodes_path, "update", "--no-color" }, { timeout = 120 })
end

-- Names a version the way Apple's list does, which xcodes matches versions
-- against, such as "27.3.0 Beta 2" for "27.3.0-beta.2".
local apple_labels = { beta = "Beta", rc = "Release Candidate", ["gm-seed"] = "GM Seed" }

function install.apple_name(version)
  local number, label, count = version:match("^([%d%.]+)%-?([%a%-]*)%.?(%d*)$")
  if number == nil or (label ~= "" and apple_labels[label] == nil) then
    return nil
  end
  local name = number
  if label ~= "" then
    name = name .. " " .. apple_labels[label]
    if count ~= "" then
      name = name .. " " .. count
    end
  end
  return name
end

local function find_archive(directory)
  local ok, output = pcall(command.output, { "ls", "-1", directory }, { timeout = 10 })
  if not ok then
    return nil
  end
  local names = {}
  for _, name in ipairs(split_lines(output)) do
    names[name] = true
  end
  for _, name in ipairs(split_lines(output)) do
    local lowered = name:lower()
    -- A .aria2 file next to the archive means xcodes has not finished it.
    local complete = names[name .. ".aria2"] == nil
    if complete and (lowered:match("%.xip$") or lowered:match("%.aea$")) then
      return directory .. "/" .. name
    end
  end
  return nil
end

local function download_with_xcodes(xcodes_path, version, build, directory, steps)
  -- The list xcodes keeps can be older than the release.
  local name = xcodes_name_for_build(xcodes_path, build)
  if name == nil and update_xcodes_list(xcodes_path) then
    name = xcodes_name_for_build(xcodes_path, build)
  end

  -- A release xcodereleases.com does not list yet is downloaded from Apple's
  -- own list, which has every release Apple publishes but no builds, so it is
  -- found by its version. verify_bundle checks its build afterwards.
  local from_apple = false
  if name == nil then
    name = install.apple_name(version)
    if name == nil then
      error("`xcodes` does not list Xcode " .. version .. " (" .. build .. ").", 0)
    end
    from_apple = true
  end

  say(
    this_step(steps)
      .. "Downloading Xcode "
      .. version
      .. " ("
      .. build
      .. ") with `xcodes`"
      .. (from_apple and ", from Apple's list, as xcodereleases.com does not list it yet" or "")
  )
  local download = { xcodes_path, "download", name }
  if from_apple then
    table.insert(download, "--data-source")
    table.insert(download, "apple")
  end
  -- A session from `fastlane spaceauth` lets xcodes sign in without a prompt,
  -- such as in CI.
  local fastlane_session = os.getenv("FASTLANE_SESSION")
  if fastlane_session ~= nil and fastlane_session ~= "" then
    table.insert(download, "--use-fastlane-auth")
  end
  for _, word in ipairs({ "--directory", directory, "--no-color" }) do
    table.insert(download, word)
  end

  -- xcodes runs in a pseudo-terminal so it reports progress as it goes, with
  -- no input so the user's terminal is left alone.
  local label = "Downloading Xcode " .. version
  local code = command.with_progress(download, label, this_step(steps), { pty = true })
  local wants_sign_in = code == command.wants_sign_in and not command.has_terminal()
  if code == command.wants_sign_in and command.has_terminal() then
    -- Signing in needs the terminal, so xcodes runs again attached to it.
    -- mise's progress display stays frozen while the terminal is handed over.
    code = command.with_progress(download, label, this_step(steps), { pty = true, terminal = true })
  end
  if from_apple then
    -- xcodes keeps one list, which Apple's replaced, so it is set back to the
    -- one from xcodereleases.com, with builds.
    update_xcodes_list(xcodes_path)
  end
  if wants_sign_in then
    error(
      "Failed to download Xcode "
        .. version
        .. " ("
        .. build
        .. "): `xcodes` needs to sign in to your Apple ID."
        .. "\nTo sign in, either:"
        .. "\n- run `mise install` yourself in a terminal, or"
        .. "\n- set `FASTLANE_SESSION` to a session from `fastlane spaceauth`.",
      0
    )
  end
  if code ~= 0 then
    error("Failed to download Xcode " .. version .. " (" .. build .. ") with `xcodes`.", 0)
  end

  local archive = find_archive(directory)
  if archive == nil then
    error("`xcodes` reported success, but no Xcode archive is in `" .. directory .. "`.", 0)
  end
  return archive
end

local function plist_value(path, key)
  local ok, output = pcall(
    command.output,
    { "/usr/libexec/PlistBuddy", "-c", "Print :" .. key, path },
    { timeout = 10 }
  )
  return ok and trim(output) or nil
end

local function bundle_identifier(bundle_path)
  return plist_value(bundle_path .. "/Contents/Info.plist", "CFBundleIdentifier")
end

local function bundle_build(bundle_path)
  return plist_value(bundle_path .. "/Contents/version.plist", "ProductBuildVersion")
end

local function unpack_archive(archive, directory, version, steps)
  command.output({ "rm", "-rf", directory })
  command.output({ "mkdir", "-p", directory })

  local unpack
  if archive:lower():match("%.aea$") then
    if not command.succeeds({ "test", "-x", system.archiveutil }) then
      error("Failed to unpack `" .. archive .. "`: this version of macOS does not have `archiveutil`.", 0)
    end
    unpack = { system.archiveutil, "extractXcodeAEA", archive }
  else
    -- xip does not check the archive's signature; verify_bundle checks the app.
    unpack = { system.xip, "--expand", archive }
  end

  say(next_step(steps) .. "Unpacking Xcode " .. version .. ", which can take a few minutes")
  -- The plugin's own lines cover what xip prints, which is shown only on failure.
  local code, details = command.result(unpack, { cwd = directory })
  if code ~= 0 then
    error("Failed to unpack `" .. archive .. "`. The archive may be damaged, or the disk may be full.\n" .. details, 0)
  end

  local contents = command.output({ "ls", "-1", directory })
  for _, name in ipairs(split_lines(contents)) do
    local candidate = directory .. "/" .. name
    if name:match("%.app$") and bundle_identifier(candidate) == "com.apple.dt.Xcode" then
      return candidate
    end
  end
  error("Failed to unpack `" .. archive .. "`: it does not contain an Xcode app.", 0)
end

local function verify_bundle(bundle_path, version, build)
  local refused = "Did not install Xcode " .. version .. " (" .. build .. "): "
  local actual_build = bundle_build(bundle_path)
  if actual_build ~= build then
    error(refused .. "the download is build " .. tostring(actual_build) .. ".", 0)
  end

  -- Checking the signature, not just who signed it, also catches an app that
  -- was changed after it was signed. It can take a few minutes.
  if not command.succeeds({ system.codesign, "--verify", "--strict", "-R", xcode_requirement, bundle_path }) then
    error(refused .. "it is not signed by Apple.", 0)
  end

  if not command.succeeds({ system.spctl, "--assess", "--type", "execute", bundle_path }) then
    error(refused .. "Gatekeeper rejected it.", 0)
  end
end

-- Downloads, verifies and installs Xcode as two steps. Returns the installed
-- app's path.
function install.install_xcode(version, build, install_dir, steps)
  local xcodes_path = install.xcodes_path()
  if xcodes_path == nil then
    return nil
  end

  local destination = install_dir .. "/Xcode-" .. version .. ".app"
  if command.succeeds({ "test", "-e", destination }) then
    error(
      "Cannot install Xcode "
        .. version
        .. " ("
        .. build
        .. "): `"
        .. destination
        .. "` already exists.\nMove it, then try again.",
      0
    )
  end

  -- Checked before downloading, which takes much longer than this.
  if not (command.succeeds({ "mkdir", "-p", install_dir }) and command.succeeds({ "test", "-w", install_dir })) then
    error(
      "Cannot install Xcode "
        .. version
        .. " ("
        .. build
        .. "): you cannot write to `"
        .. install_dir
        .. "`.\nSet the `install_dir` option to a folder you can write to.",
      0
    )
  end

  local directory = cache_directory(build)
  command.output({ "mkdir", "-p", directory })

  -- An archive left by an earlier attempt that failed after downloading is reused.
  local archive = find_archive(directory)
  if archive ~= nil then
    say(next_step(steps) .. "Xcode " .. version .. " (" .. build .. ") is already downloaded")
  else
    next_step(steps)
    archive = download_with_xcodes(xcodes_path, version, build, directory, steps)
  end
  local ok, bundle_path = pcall(function()
    local path = unpack_archive(archive, directory .. "/expanded", version, steps)
    -- Checking the signature reads every file in Xcode, so it can take minutes.
    say(this_step(steps) .. "Checking that Apple signed Xcode " .. version .. ", which can take a few minutes")
    verify_bundle(path, version, build)
    return path
  end)
  if not ok then
    -- A damaged or wrong archive would otherwise be reused on the next try.
    command.output({ "rm", "-rf", directory })
    error(bundle_path, 0)
  end

  if not command.succeeds({ "mv", bundle_path, destination }) then
    error(
      "Failed to move Xcode "
        .. version
        .. " ("
        .. build
        .. ") into `"
        .. install_dir
        .. "`.\nSet the `install_dir` option to a folder you can write to.",
      0
    )
  end

  command.output({ "rm", "-rf", directory })
  say(this_step(steps) .. "Installed Xcode " .. version .. " (" .. build .. ") at " .. destination)
  return destination
end

local function first_launch_complete(developer_dir)
  return command.succeeds(with_developer_dir(developer_dir, { system.xcodebuild, "-checkFirstLaunchStatus" }))
end

function install.needs_setup(developer_dir)
  return not first_launch_complete(developer_dir)
end

-- Returns whether sudo has a password saved. Raises an error that says what to
-- run if it doesn't and there is no one to ask for it.
local function require_administrator(failed)
  if command.succeeds({ system.sudo, "-n", "true" }) then
    return true
  elseif not command.has_terminal() then
    error(failed .. ": it needs an administrator password.\nRun `mise install` yourself in a terminal.", 0)
  end
  return false
end

-- Runs commands as an administrator, and says so.
--
--   step    the step number, such as "(1/3) "
--   doing   what they do, such as "Setting up Xcode 27.2.0"
--   failed  how errors start, such as "Failed to set up Xcode 27.2.0 (27B52)"
--   label   what progress lines say, such as "Installing packages"
local function run_as_administrator(commands, step, doing, failed, label)
  local password_cached = require_administrator(failed)
  say(step .. doing .. (password_cached and "" or ", which needs your administrator password"))
  -- The commands run in one sudo, which asks for the password at most once.
  -- -n makes sudo fail instead of asking, should the saved password expire
  -- before this runs without a terminal.
  local words = { system.sudo, "/bin/sh", "-c", command.script(commands) }
  if password_cached then
    table.insert(words, 2, "-n")
  end
  if command.with_progress(words, label, step, { terminal = not password_cached }) ~= 0 then
    -- sudo and the commands print why above.
    error(failed .. ".\nRun `mise install` to try again.", 0)
  end
end

-- Does what Xcode asks for the first time it opens, so its tools work from
-- the command line without opening it: accepts the license, installs its
-- first-launch packages, and turns on developer mode, so debugging doesn't
-- ask for a password. Each step needs an administrator, as it does in Xcode.
local function run_first_launch(developer_dir, version, build, steps)
  local step = next_step(steps)
  run_as_administrator(
    {
      with_developer_dir(developer_dir, { system.xcodebuild, "-license", "accept" }),
      with_developer_dir(developer_dir, { system.xcodebuild, "-runFirstLaunch" }),
      { system.devtoolssecurity, "-enable" },
      { system.dseditgroup, "-o", "edit", "-t", "group", "-a", "staff", "_developer" },
    },
    step,
    "Setting up Xcode " .. version,
    "Failed to set up Xcode " .. version .. " (" .. build .. ")",
    "Installing packages"
  )
  say(step .. "Set up Xcode " .. version)
end

-- Marks the Xcode build as checked so Xcode does not offer to install
-- components when it first opens. This mirrors what xcodes does.
local function mark_install_checked(bundle_path)
  local build = bundle_build(bundle_path)
  if build == nil then
    return
  end
  pcall(function()
    local cache = trim(command.output({ system.getconf, "DARWIN_USER_CACHE_DIR" }, { timeout = 10 }))
    local macos_build = trim(command.output({ system.sw_vers, "-buildVersion" }, { timeout = 10 }))
    command.output(
      { "touch", cache .. "com.apple.dt.Xcode.InstallCheckCache_" .. macos_build .. "_" .. build },
      { timeout = 10 }
    )
  end)
end

-- Simulator platforms by their -downloadPlatform name: the SDK name and
-- simulator platform simctl uses for them, and how to describe them.
local platforms = {
  ios = { sdk = "iphoneos", simulator = "com.apple.platform.iphonesimulator", name = "iOS" },
  watchos = { sdk = "watchos", simulator = "com.apple.platform.watchsimulator", name = "watchOS" },
  tvos = { sdk = "appletvos", simulator = "com.apple.platform.appletvsimulator", name = "tvOS" },
  visionos = { sdk = "xros", simulator = "com.apple.platform.xrsimulator", name = "visionOS" },
}

-- Commands that print what is installed as JSON.
local list_runtimes = { system.xcrun, "simctl", "runtime", "list", "-j" }
local match_runtimes = { system.xcrun, "simctl", "runtime", "match", "list", "-j" }

local function show_component(component)
  return { system.xcodebuild, "-showComponent", component, "-json" }
end

-- Runs one of them and returns what it prints. Raises an error if it can't.
local function query(developer_dir, words)
  local output = command.output(with_developer_dir(developer_dir, words), { timeout = 60, quiet = true })
  local result = json.decode(output)
  if type(result) ~= "table" then
    error("unexpected output", 0)
  end
  return result
end

-- Returns the ready runtime with a version such as "26.0", or a build such as
-- "23A343", or nil.
local function find_runtime(runtimes, known, version)
  for _, runtime in pairs(runtimes) do
    if
      runtime.platformIdentifier == known.simulator
      and runtime.state == "Ready"
      and (runtime.build == version or util.same_version(runtime.version, version))
    then
      return runtime
    end
  end
  return nil
end

-- Returns the build of the ready runtime with this version or build, or nil.
local function runtime_build_for_version(developer_dir, known, version)
  local ok, runtime = pcall(function()
    return find_runtime(query(developer_dir, list_runtimes), known, version)
  end)
  return ok and runtime and runtime.build or nil
end

local components = {
  metaltoolchain = "Metal Toolchain",
  devicesupport = "Device Support",
}

-- Returns the SDK version Xcode has for a platform, and the installed runtime
-- it uses.
local function platform_match(matches, runtimes, known)
  for sdk, match in pairs(matches) do
    if sdk:sub(1, #known.sdk) == known.sdk then
      for _, runtime in pairs(runtimes) do
        if runtime.build == match.chosenRuntimeBuild and runtime.state == "Ready" then
          return match.sdkVersion, runtime
        end
      end
      return match.sdkVersion, nil
    end
  end
  return nil, nil
end

-- Returns the SDK version this Xcode has for a platform, and the build of the
-- simulator runtime it would use if that is installed. simctl names a runtime
-- for every SDK even when it is missing, so the build is checked against the
-- installed runtimes.
local function platform_status(developer_dir, known)
  local ok, sdk_version, runtime = pcall(function()
    return platform_match(query(developer_dir, match_runtimes), query(developer_dir, list_runtimes), known)
  end)
  if not ok then
    return nil, nil
  end
  return sdk_version, runtime and runtime.build
end

-- The package a Device Support update comes in. xcodebuild downloads it to
-- the user's Library, where it reports whether what it holds is installed.
local device_support_package = "XcodeSystemResources.pkg"

local function is_device_support(component)
  return component:lower() == "devicesupport"
end

-- Asks xcodebuild about a component. Raises an error if it can't.
local function query_component(developer_dir, component)
  local words = show_component(component)
  local ok, details = pcall(query, developer_dir, words)
  if ok then
    return details
  end
  -- xcodebuild crashes when a Device Support update isn't downloaded yet,
  -- naming the package it can't find.
  if is_device_support(component) then
    local ran, _, output = pcall(command.result, with_developer_dir(developer_dir, words), { timeout = 60 })
    if ran and output:find(device_support_package, 1, true) then
      return { status = "not installed" }
    end
  end
  error(details, 0)
end

-- Whether a status from xcodebuild means a Device Support update is downloaded
-- but not installed.
local function component_downloaded(status)
  return tostring(status or ""):lower():match("^downloaded and will install") ~= nil
end

-- Whether a status from xcodebuild means a component is installed, or nil if
-- it doesn't say. The Metal Toolchain is "installed",
-- "installedUpdateAvailable" or "uninstalled". Device Support is "Up-to-date",
-- or has "No updates" for this Xcode.
local function component_installed(status)
  if component_downloaded(status) then
    return false
  end
  status = tostring(status or ""):lower()
  if
    status:match("^installed")
    or status == "no updates"
    or status == "nothing to download"
    or status == "up-to-date"
  then
    return true
  end
  if
    status == "uninstalled"
    or status == "not installed"
    or status:match("^downloading")
    or status:match("^download failed")
  then
    return false
  end
  return nil
end

-- Returns whether a component is installed, the build this Xcode uses, which
-- xcodebuild reports even before it is downloaded, and whether it is
-- downloaded but not installed.
local function component_status(developer_dir, component)
  local ok, details = pcall(query_component, developer_dir, component)
  if not ok then
    return false, nil, false
  end
  return component_installed(details.status) == true, details.buildVersion, component_downloaded(details.status)
end

function install.extras_count(options)
  return #option_list(options.platforms) + #option_list(options.components)
end

-- The requested components, with Device Support last: it may need a password,
-- which shouldn't keep the others from being installed.
local function requested_components(options)
  local result, last = {}, {}
  for _, component in ipairs(option_list(options.components)) do
    table.insert(is_device_support(component) and last or result, component)
  end
  for _, component in ipairs(last) do
    table.insert(result, component)
  end
  return result
end

-- The requested platforms and components as one line, such as
-- "iOS iOS@26.0, metalToolchain".
function install.requested_extras(options)
  return table.concat(option_list(options.platforms), " ") .. ", " .. table.concat(option_list(options.components), " ")
end

-- Splits a platform entry such as "iOS" or "iOS@26.0" into the platform's
-- details (nil for a name the plugin does not know, which is passed to
-- xcodebuild as given), its -downloadPlatform name and the exact version
-- asked for, if any.
local function parse_platform(entry)
  local platform, runtime_version = entry:match("^([^@]+)@(.+)$")
  platform = platform or entry
  return platforms[platform:lower()], platform, runtime_version
end

-- Raises an error if a requested platform is one the plugin can't check.
function install.require_known_platforms(options)
  for _, entry in ipairs(option_list(options.platforms)) do
    local known, platform = parse_platform(entry)
    if known == nil then
      error(
        "`" .. platform .. "` is not a known platform.\nSet `platforms` to `iOS`, `tvOS`, `visionOS` or `watchOS`.",
        0
      )
    end
  end
end

function install.developer_dir_build(developer_dir)
  local bundle_path = developer_dir:match("^(.*%.app)/Contents/Developer$")
  return (bundle_path and bundle_build(bundle_path)) or "unknown"
end

-- Returns the names of requested platforms and components that are not
-- installed, or are newer than this Xcode supports (so PostInstall reports
-- why), and the paths of those that are, or nil if Apple's tools don't say
-- where they all are. Raises an error if it can't tell what is installed, so
-- nothing is downloaded on a guess.
function install.missing_extras(developer_dir, options, version)
  local function cannot_tell(words)
    local shown = table.concat(words, " "):gsub("^/usr/bin/", "")
    error(
      "Failed to check what is installed for Xcode "
        .. version
        .. " ("
        .. install.developer_dir_build(developer_dir)
        .. ").\nTo see why, run `mise exec xcode@"
        .. version
        .. " -- "
        .. shown
        .. "`.",
      0
    )
  end

  local function ask(words, component)
    local ok, result = pcall(component and query_component or query, developer_dir, component or words)
    if not ok then
      cannot_tell(words)
    end
    return result
  end

  local missing, paths, all_found = {}, {}, true
  local function found_at(path)
    if type(path) == "string" and path ~= "" then
      table.insert(paths, path)
    else
      all_found = false
    end
  end

  local requested_platforms = option_list(options.platforms)
  if #requested_platforms > 0 then
    local matches, runtimes = ask(match_runtimes), ask(list_runtimes)
    for _, entry in ipairs(requested_platforms) do
      local known, _, runtime_version = parse_platform(entry)
      local sdk_version, runtime = platform_match(matches, runtimes, known)
      if runtime_version ~= nil then
        local too_new = sdk_version ~= nil and util.version_is_newer(runtime_version, sdk_version)
        runtime = not too_new and find_runtime(runtimes, known, runtime_version) or nil
      end
      if runtime ~= nil then
        found_at(runtime.path)
      else
        local shown_version = runtime_version or sdk_version
        table.insert(missing, known.name .. (shown_version and (" " .. shown_version) or "") .. " Simulator")
      end
    end
  end

  for _, component in ipairs(requested_components(options)) do
    local words = show_component(component)
    local details = ask(words, component)
    local installed = component_installed(details.status)
    if installed == nil then
      cannot_tell(words)
    elseif not installed then
      table.insert(missing, components[component:lower()] or component)
    elseif not is_device_support(component) then
      -- Device Support becomes part of macOS, so it has no path to report.
      found_at(details.assetPath)
    end
  end

  return missing, all_found and paths or nil
end

-- Runs an xcodebuild download in a pseudo-terminal so it reports progress, and
-- returns whether it succeeded.
local function run_xcodebuild_download(developer_dir, words, name, steps, variable)
  local download = { system.xcodebuild }
  for _, word in ipairs(words) do
    table.insert(download, word)
  end
  download = with_developer_dir(developer_dir, download, variable)
  return command.with_progress(download, "Downloading " .. name, this_step(steps), { pty = true }) == 0
end

-- xcodebuild prints why above.
local function download_failed(name)
  return "Failed to download " .. name .. ".\nRun `mise install` to try again."
end

local function device_support_failed(version, build)
  return "Failed to install Device Support for Xcode " .. version .. " (" .. build .. ")"
end

-- Raises an error that says what to run, if a Device Support update can't be
-- installed because there is no one to ask for the password it needs.
function install.require_device_support_administrator(developer_dir, version)
  require_administrator(device_support_failed(version, install.developer_dir_build(developer_dir)))
end

-- Installs a Device Support update after xcodebuild downloads it. xcodebuild
-- can install it too, but as an administrator it uses root's Library, so it
-- would download the update again and still report it as missing to the user.
local function install_device_support(developer_dir, version, build, step)
  local failed = device_support_failed(version, build)
  local installed, _, downloaded = component_status(developer_dir, "deviceSupport")
  if installed then
    -- This Mac already has what the update holds.
    return
  elseif not downloaded then
    error(failed .. ".\nRun `mise install` to try again.", 0)
  end
  -- xcodebuild uses the home folder of the account, whatever HOME is.
  local account = trim(command.output({ system.id, "-P" }, { timeout = 10 }))
  local package = account:match("([^:]*):[^:]*$")
    .. "/Library/Developer/Packages/"
    .. build
    .. "/"
    .. device_support_package
  run_as_administrator(
    { { system.installer, "-pkg", package, "-target", "/" } },
    step,
    "Installing Device Support",
    failed,
    "Installing Device Support"
  )
end

local function download_extras(developer_dir, options, version, build, steps)
  for _, entry in ipairs(option_list(options.platforms)) do
    -- "iOS" is the runtime that matches this Xcode; "iOS@26.0" is an exact
    -- older version, for testing on it.
    local known, platform, runtime_version = parse_platform(entry)
    local display = known and known.name or platform
    local name, installed_build
    if runtime_version ~= nil then
      name = display .. " " .. runtime_version .. " Simulator"
      if known ~= nil then
        local sdk_version = platform_status(developer_dir, known)
        if sdk_version ~= nil and util.version_is_newer(runtime_version, sdk_version) then
          error(
            "Cannot use "
              .. name
              .. " with Xcode "
              .. version
              .. " ("
              .. build
              .. "), whose latest supported version is "
              .. display
              .. " "
              .. sdk_version
              .. ".",
            0
          )
        end
        installed_build = runtime_build_for_version(developer_dir, known, runtime_version)
      end
    else
      name = display .. " Simulator"
      if known ~= nil then
        local sdk_version
        sdk_version, installed_build = platform_status(developer_dir, known)
        name = display .. (sdk_version and (" " .. sdk_version) or "") .. " Simulator"
      end
    end
    if installed_build ~= nil then
      say(next_step(steps) .. name .. " is already installed (" .. installed_build .. ")")
    else
      local found = known and runtime_version and simulators.look_up(known.sdk, runtime_version, version)
      if found and found.needs then
        error(
          "Cannot install "
            .. name
            .. " with Xcode "
            .. version
            .. " ("
            .. build
            .. "): it needs "
            .. found.needs
            .. ".\nChange its version in `platforms`.",
          0
        )
      end
      say(next_step(steps) .. "Downloading " .. name)
      local words, variable = { "-downloadPlatform", platform }, nil
      if found then
        words, variable = simulators.download(platform, found)
      elseif runtime_version ~= nil then
        table.insert(words, "-buildVersion")
        table.insert(words, runtime_version)
      end
      local downloaded = run_xcodebuild_download(developer_dir, words, name, steps, variable)
      if found then
        simulators.remove(found.folder)
      end
      if not downloaded then
        error(download_failed(name), 0)
      end
      say(this_step(steps) .. "Installed " .. name)
    end
  end

  for _, component in ipairs(requested_components(options)) do
    local name = components[component:lower()] or component
    local installed, component_build, downloaded = component_status(developer_dir, component)
    local build_note = component_build and (" (" .. component_build .. ")") or ""
    if installed then
      say(next_step(steps) .. name .. " is already installed" .. build_note)
    else
      local step = next_step(steps)
      if not downloaded then
        say(step .. "Downloading " .. name .. build_note)
        if not run_xcodebuild_download(developer_dir, { "-downloadComponent", component }, name, steps) then
          error(download_failed(name .. build_note), 0)
        end
      end
      if is_device_support(component) then
        install_device_support(developer_dir, version, build, step)
      end
      say(step .. "Installed " .. name .. build_note)
    end
  end
end

-- The Xcodes made ready so far. mise runs PreInstall and PostInstall of a new
-- install in one Lua state, so PostInstall can tell that PreInstall did this.
local prepared = {}

function install.is_prepared(developer_dir)
  return prepared[developer_dir] == true
end

-- Makes an installed Xcode ready to use from the command line.
-- setup_counted says whether setup was planned as a step, which it is for a
-- new Xcode before anyone knows whether it needs it.
function install.prepare(developer_dir, options, version, build, steps, setup_counted)
  local bundle_path = developer_dir:match("^(.*%.app)/Contents/Developer$")

  if not first_launch_complete(developer_dir) then
    run_first_launch(developer_dir, version, build, steps)
  elseif setup_counted then
    say(next_step(steps) .. "Xcode " .. version .. " is already set up")
  end
  if bundle_path ~= nil then
    mark_install_checked(bundle_path)
  end
  download_extras(developer_dir, options, version, build, steps)
  prepared[developer_dir] = true
end

return install
