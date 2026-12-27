-- MiseInstallSatisfied and repairing an installed Xcode when platforms or
-- components are added later.

local check = require("support.check")
local mac = require("support.mac")
local test = check.test

local app = "/Applications/Xcode-27.2.0.app"
local developer_dir = app .. "/Contents/Developer"
local folder = "/Users/me/.local/share/mise/installs/xcode/27.2.0"

local function world(overrides)
  local description = {
    apps = {
      [app] = {
        build = "27B52",
        sdks = {
          iphoneos = { version = "27.2", runtime = "23C54" },
          watchos = { version = "27.2", runtime = "23S30" },
        },
        components = { metalToolchain = { build = "17C48" } },
      },
    },
    paths = { [folder] = { target = developer_dir } },
  }
  for key, value in pairs(overrides or {}) do
    description[key] = value
  end
  local w = mac.new(description)
  if description.releases == nil then
    -- Checking and repairing a linked Xcode work offline, so fetching the list
    -- of releases fails.
    w.http[mac.releases_url] = nil
  end
  return w
end

local function satisfied(w, options)
  return w:hook("MiseInstallSatisfied", { version = "27.2.0", path = folder, options = options })
end

local function repair(w, options)
  return w:hook("PostInstall", {
    sdkInfo = { xcode = { version = "27.2.0", path = folder } },
    options = options,
  })
end

test("is satisfied without network when no platforms or components are requested", function()
  local w = world()

  check.equal(satisfied(w), { satisfied = true })
  check.lines(w.transcript, {})
end)

test("is satisfied when install = false even if platforms or components are missing", function()
  local w = world()
  local options = { install = false, platforms = { "iOS" }, components = { "metalToolchain" } }

  check.equal(satisfied(w, options), { satisfied = true })
end)

test("reports a missing simulator platform, repairs it in PostInstall, then is satisfied", function()
  local w = world()
  local options = { platforms = { "iOS" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing iOS 27.2 Simulator" })

  repair(w, options)

  check.lines(w.transcript, {
    "> (1/1) Downloading iOS 27.2 Simulator",
    "$ xcodebuild -downloadPlatform iOS",
    "> (1/1) Installed iOS 27.2 Simulator",
  })
  check.equal(satisfied(w, options), { satisfied = true })
end)

test("reports a missing older simulator version, repairs it in PostInstall, then is satisfied", function()
  local w = world()
  local options = { platforms = { "iOS@26.0" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing iOS 26.0 Simulator" })

  repair(w, options)

  check.lines(w.transcript, {
    "> (1/1) Downloading iOS 26.0 Simulator",
    "$ xcodebuild -downloadPlatform iOS -buildVersion 26.0",
    "> (1/1) Installed iOS 26.0 Simulator",
  })
  check.equal(satisfied(w, options), { satisfied = true })
end)

test("reports a simulator newer than Xcode supports as unsatisfied so PostInstall fails with why", function()
  local w = world({ runtimes = { { platform = "iOS", version = "27.3", build = "24A10" } } })
  local options = { platforms = { "iOS@27.3" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing iOS 27.3 Simulator" })
  check.fails(function()
    repair(w, options)
  end, "Cannot use iOS 27.3 Simulator with Xcode 27.2.0 (27B52), whose latest supported version is iOS 27.2.")
end)

test("finds an older simulator by a shorter version or by its build", function()
  local w = world({ runtimes = { { platform = "iOS", version = "26.0", build = "23A343" } } })

  for _, platform in ipairs({ "iOS@26", "iOS@26.0", "iOS@26.0.0", "iOS@23A343" }) do
    check.equal(satisfied(w, { platforms = { platform } }), { satisfied = true }, platform)
  end
  check.equal(
    satisfied(w, { platforms = { "iOS@26.1" } }),
    { satisfied = false, reason = "missing iOS 26.1 Simulator" }
  )
end)

test("doesn't take a simulator's build for a version newer than Xcode supports", function()
  local w = world({ runtimes = { { platform = "iOS", version = "17.5", build = "21F79" } } })
  w.apps[app].sdks.iphoneos = { version = "18.6", runtime = "22G86" }

  check.equal(satisfied(w, { platforms = { "iOS@21F79" } }), { satisfied = true })
end)

test("reports a simulator that is installed but can't be used", function()
  local w = world({
    runtimes = {
      { platform = "iOS", version = "27.2", build = "23C54", state = "Unusable" },
      { platform = "iOS", version = "26.0", build = "23A343", state = "Unusable" },
    },
  })

  check.equal(
    satisfied(w, { platforms = { "iOS", "iOS@26.0" } }),
    { satisfied = false, reason = "missing iOS 27.2 Simulator, iOS 26.0 Simulator" }
  )
end)

test("reports a missing component, repairs it in PostInstall, then is satisfied", function()
  local w = world()
  local options = { components = { "metalToolchain" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing Metal Toolchain" })

  repair(w, options)

  check.lines(w.transcript, {
    "> (1/1) Downloading Metal Toolchain (17C48)",
    "$ xcodebuild -downloadComponent metalToolchain",
    "> (1/1) Installed Metal Toolchain (17C48)",
  })
  check.equal(satisfied(w, options), { satisfied = true })
end)

test("reports only what is missing when some platforms are already installed", function()
  local w = world({ runtimes = { { platform = "iOS", version = "27.2", build = "23C54" } } })
  local options = { platforms = { "iOS", "watchOS" }, components = { "metalToolchain" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing watchOS 27.2 Simulator, Metal Toolchain" })

  repair(w, options)

  check.lines(w.transcript, {
    "> (1/3) iOS 27.2 Simulator is already installed (23C54)",
    "> (2/3) Downloading watchOS 27.2 Simulator",
    "$ xcodebuild -downloadPlatform watchOS",
    "> (2/3) Installed watchOS 27.2 Simulator",
    "> (3/3) Downloading Metal Toolchain (17C48)",
    "$ xcodebuild -downloadComponent metalToolchain",
    "> (3/3) Installed Metal Toolchain (17C48)",
  })
  check.equal(satisfied(w, options), { satisfied = true })
end)

test("repairs a mise-linked Xcode on an unindexed volume without replacing its symlink", function()
  local linked_app = "/Volumes/Tools/Xcode-27.2.app"
  local w = mac.new({
    apps = {
      [linked_app] = {
        build = "27B52",
        indexed = false,
        components = { metalToolchain = { build = "17C48" } },
      },
    },
    paths = { [folder] = { target = linked_app } },
  })
  local options = { components = { "metalToolchain" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing Metal Toolchain" })

  repair(w, options)

  check.lines(w.transcript, {
    "> (1/1) Downloading Metal Toolchain (17C48)",
    "$ xcodebuild -downloadComponent metalToolchain",
    "> (1/1) Installed Metal Toolchain (17C48)",
  })
  check.equal(w.paths[folder], { target = linked_app })
  check.equal(satisfied(w, options), { satisfied = true })
end)

test("runs first-launch setup during repair when the installed Xcode is not set up yet", function()
  local w = world()
  w.apps[app].set_up = false
  local options = { components = { "metalToolchain" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "Xcode is not set up" })

  repair(w, options)

  check.lines(w.transcript, {
    "> (1/2) Setting up Xcode 27.2.0",
    "$ sudo xcodebuild -license accept",
    "$ sudo xcodebuild -runFirstLaunch",
    "$ sudo DevToolsSecurity -enable",
    "$ sudo dseditgroup -o edit -t group -a staff _developer",
    "> (1/2) Set up Xcode 27.2.0",
    "> (2/2) Downloading Metal Toolchain (17C48)",
    "$ xcodebuild -downloadComponent metalToolchain",
    "> (2/2) Installed Metal Toolchain (17C48)",
  })
  check.equal(satisfied(w, options), { satisfied = true })
end)

test("is satisfied when Xcode has no device support to download", function()
  for _, status in ipairs({ "No updates", "Nothing to download", "Up-to-date" }) do
    local w = world()
    w.apps[app].components.deviceSupport = { status = status }

    check.equal(satisfied(w, { components = { "deviceSupport" } }), { satisfied = true }, status)
  end
end)

local package = "/Users/me/Library/Developer/Packages/27B52/XcodeSystemResources.pkg"

test("downloads and installs a device support update", function()
  local w = world()
  w.apps[app].components.deviceSupport = { update = "available" }
  local options = { components = { "deviceSupport" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing Device Support" })

  repair(w, options)

  check.lines(w.transcript, {
    "> (1/1) Downloading Device Support",
    "$ xcodebuild -downloadComponent deviceSupport",
    "> (1/1) Installing Device Support",
    "$ sudo installer -pkg " .. package .. " -target /",
    "> (1/1) Installed Device Support",
  })
  check.equal(satisfied(w, options), { satisfied = true })
end)

test("installs a device support update that is only downloaded, asking for the password", function()
  local w = world({ sudo_cached = false, terminal = true })
  w.apps[app].components.deviceSupport = { update = "downloaded" }
  local options = { components = { "deviceSupport" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing Device Support" })

  repair(w, options)

  check.lines(w.transcript, {
    "> (1/1) Installing Device Support, which needs your administrator password",
    "$ sudo installer -pkg " .. package .. " -target /",
    "> (1/1) Installed Device Support",
  })
  check.equal(satisfied(w, options), { satisfied = true })
end)

test("says what to run when device support needs a password and there is no terminal", function()
  local w = world({ sudo_cached = false })
  w.apps[app].components.deviceSupport = { update = "available" }
  local options = { components = { "deviceSupport" } }

  check.fails(
    function()
      repair(w, options)
    end,
    "Failed to install Device Support for Xcode 27.2.0 (27B52): it needs an administrator password.\n"
      .. "Run `mise install` yourself in a terminal."
  )

  check.fails(
    function()
      satisfied(w, options)
    end,
    "Failed to install Device Support for Xcode 27.2.0 (27B52): it needs an administrator password.\n"
      .. "Run `mise install` yourself in a terminal."
  )
end)

test("repairs what needs no password before device support, which may", function()
  local w = world({ sudo_cached = false })
  w.apps[app].components.deviceSupport = { update = "downloaded" }
  local options = { components = { "deviceSupport", "metalToolchain" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing Metal Toolchain, Device Support" })
  check.fails(function()
    repair(w, options)
  end, "it needs an administrator password.")

  check.lines(w.transcript, {
    "> (1/2) Downloading Metal Toolchain (17C48)",
    "$ xcodebuild -downloadComponent metalToolchain",
    "> (1/2) Installed Metal Toolchain (17C48)",
  })
end)

test("finds a downloaded device support update in the account's home, not HOME", function()
  local w = world({ env = { HOME = "/tmp/agent" } })
  w.apps[app].components.deviceSupport = { update = "downloaded" }

  repair(w, { components = { "deviceSupport" } })

  check.lines(w.transcript, {
    "> (1/1) Installing Device Support",
    "$ sudo installer -pkg " .. package .. " -target /",
    "> (1/1) Installed Device Support",
  })
end)

test("needs no password when the Mac already has what a device support update installs", function()
  local w = world({ sudo_cached = false })
  w.apps[app].components.deviceSupport = { update = "available", on_disk = true }

  repair(w, { components = { "deviceSupport" } })

  check.lines(w.transcript, {
    "> (1/1) Downloading Device Support",
    "$ xcodebuild -downloadComponent deviceSupport",
    "> (1/1) Installed Device Support",
  })
end)

test("fails when device support can't be installed", function()
  local w = world({ sudo_fails = true })
  w.apps[app].components.deviceSupport = { update = "downloaded" }

  check.fails(function()
    repair(w, { components = { "deviceSupport" } })
  end, "Failed to install Device Support for Xcode 27.2.0 (27B52).\nRun `mise install` to try again.")
end)

test("fails, instead of saying it's installed, when a device support download changes nothing", function()
  local w = world()
  w.apps[app].components.deviceSupport = { status = "Not installed" }

  check.fails(function()
    repair(w, { components = { "deviceSupport" } })
  end, "Failed to install Device Support for Xcode 27.2.0 (27B52).\nRun `mise install` to try again.")
end)

test("fails when it can't tell whether device support is installed", function()
  local w = world({ prints = { ["xcodebuild -showComponent"] = false } })

  check.fails(
    function()
      satisfied(w, { components = { "deviceSupport" } })
    end,
    "Failed to check what is installed for Xcode 27.2.0 (27B52).\n"
      .. "To see why, run `mise exec xcode@27.2.0 -- xcodebuild -showComponent deviceSupport -json`."
  )
end)

test("keeps a component that has an update available", function()
  local w = world()
  w.apps[app].components.metalToolchain.status = "installedUpdateAvailable"

  check.equal(satisfied(w, { components = { "metalToolchain" } }), { satisfied = true })
end)

test("fails, instead of reporting something missing, when it can't tell what is installed", function()
  local show = "xcodebuild -showComponent"
  for _, case in ipairs({
    { prints = { ["simctl runtime match list"] = false }, run = "xcrun simctl runtime match list -j" },
    { prints = { ["simctl runtime list"] = false }, run = "xcrun simctl runtime list -j" },
    { prints = { ["simctl runtime list"] = "not JSON" }, run = "xcrun simctl runtime list -j" },
    { prints = { [show] = false }, run = "xcodebuild -showComponent metalToolchain -json" },
    { prints = { [show] = "not JSON" }, run = "xcodebuild -showComponent metalToolchain -json" },
    { prints = { [show] = '{"status": "unknown"}' }, run = "xcodebuild -showComponent metalToolchain -json" },
  }) do
    local w = world({
      prints = case.prints,
      runtimes = { { platform = "iOS", version = "27.2", build = "23C54" } },
    })

    check.fails(
      function()
        satisfied(w, { platforms = { "iOS" }, components = { "metalToolchain" } })
      end,
      "Failed to check what is installed for Xcode 27.2.0 (27B52).\n"
        .. "To see why, run `mise exec xcode@27.2.0 -- "
        .. case.run
        .. "`."
    )
  end
end)

test("fails for a component Xcode doesn't know", function()
  local w = world()

  check.fails(function()
    satisfied(w, { components = { "metalToolchian" } })
  end, "Failed to check what is installed for Xcode 27.2.0 (27B52).")
end)

test("fails for a mistyped platform, even when Xcode is not set up", function()
  for _, set_up in ipairs({ true, false }) do
    local w = world()
    w.apps[app].set_up = set_up

    check.fails(function()
      satisfied(w, { platforms = { "iSO" } })
    end, "`iSO` is not a known platform.\nSet `platforms` to `iOS`, `tvOS`, `visionOS` or `watchOS`.")
  end
end)

test("links an unlinked install folder and downloads what is missing in one repair", function()
  local w = world({ releases = { "27.2.0+27B52" }, paths = { [folder] = "dir" } })
  local options = { components = { "metalToolchain" } }

  check.equal(satisfied(w, options), { satisfied = false, reason = "Xcode installation is not linked" })

  repair(w, options)

  check.lines(w.transcript, {
    "$ ln -s " .. developer_dir .. " " .. folder,
    "> (1/1) Downloading Metal Toolchain (17C48)",
    "$ xcodebuild -downloadComponent metalToolchain",
    "> (1/1) Installed Metal Toolchain (17C48)",
  })
  check.equal(satisfied(w, options), { satisfied = true })
end)

test("only links the folder in PostInstall when PreInstall already downloaded what is missing", function()
  local w = world({ releases = { "27.2.0+27B52" }, paths = { [folder] = "dir" } })
  local options = { components = { "metalToolchain" } }

  w:hook("PreInstall", { version = "27.2.0", options = options })
  repair(w, options)

  check.lines(w.transcript, {
    "> (1/1) Downloading Metal Toolchain (17C48)",
    "$ xcodebuild -downloadComponent metalToolchain",
    "> (1/1) Installed Metal Toolchain (17C48)",
    "$ ln -s " .. developer_dir .. " " .. folder,
  })
  check.equal(satisfied(w, options), { satisfied = true })
end)

-- After a check passes, Apple's slow tools aren't asked again for a day while
-- everything it found is still there. These tests make the tools fail, so a
-- check that asks them fails too.

local everything = { platforms = { "iOS" }, components = { "metalToolchain" } }

local function checked_world(overrides)
  local w = world(overrides)
  w.runtimes = { { platform = "iOS", version = "27.2", build = "23C54" } }
  w.apps[app].components.metalToolchain.installed = true
  check.equal(satisfied(w, everything), { satisfied = true })
  return w
end

local function break_tools(w)
  w.prints = { ["simctl runtime list"] = false, ["xcodebuild -showComponent"] = false }
end

test("doesn't ask Apple's tools again while what a check found is still there", function()
  local w = checked_world()
  break_tools(w)

  w.now = w.now + 23 * 60 * 60

  check.equal(satisfied(w, everything), { satisfied = true })
end)

test("remembers a check of an app linked with mise link", function()
  local w = checked_world({ paths = { [folder] = { target = app } } })
  break_tools(w)

  check.equal(satisfied(w, everything), { satisfied = true })
end)

test("asks Apple's tools again after a day, or if the clock was set back", function()
  for _, seconds in ipairs({ 25 * 60 * 60, -60 }) do
    local w = checked_world()
    break_tools(w)

    w.now = w.now + seconds

    check.fails(function()
      satisfied(w, everything)
    end, "Failed to check what is installed for Xcode 27.2.0 (27B52).")
  end
end)

test("notices a simulator or component that was deleted after a check", function()
  local w = checked_world()
  w.runtimes = {}
  check.equal(satisfied(w, everything), { satisfied = false, reason = "missing iOS 27.2 Simulator" })

  w = checked_world()
  w.apps[app].components.metalToolchain.installed = false
  check.equal(satisfied(w, everything), { satisfied = false, reason = "missing Metal Toolchain" })
end)

test("checks again when another Xcode replaces the one that was checked", function()
  local w = checked_world()
  w.apps[app].build = "27B99"
  w.apps[app].sdks.iphoneos = { version = "27.2", runtime = "23C99" }

  check.equal(satisfied(w, everything), { satisfied = false, reason = "missing iOS 27.2 Simulator" })
end)

test("checks again when the folder links to another Xcode", function()
  local other = "/Applications/Xcode-other.app"
  local w = checked_world({
    apps = {
      [app] = {
        build = "27B52",
        sdks = { iphoneos = { version = "27.2", runtime = "23C54" } },
        components = { metalToolchain = { build = "17C48" } },
      },
      [other] = {
        build = "27B52",
        sdks = { iphoneos = { version = "27.2", runtime = "23C54" } },
        components = { metalToolchain = { build = "17C49" } },
      },
    },
  })
  w.paths[folder] = { target = other .. "/Contents/Developer" }

  check.equal(satisfied(w, everything), { satisfied = false, reason = "missing Metal Toolchain" })
end)

test("checks a platform that was added to the options after a check", function()
  local w = checked_world()

  check.equal(
    satisfied(w, { platforms = { "iOS", "watchOS" }, components = { "metalToolchain" } }),
    { satisfied = false, reason = "missing watchOS 27.2 Simulator" }
  )
end)

test("remembers a check for each set of options, for projects that share an Xcode", function()
  local w = checked_world()
  check.equal(satisfied(w, { platforms = { "iOS" } }), { satisfied = true })
  break_tools(w)

  check.equal(satisfied(w, everything), { satisfied = true })
  check.equal(satisfied(w, { platforms = { "iOS" } }), { satisfied = true })
end)

test("keeps asking Apple's tools when they don't say where a simulator or component is", function()
  local options = { components = { "metalToolchain" } }
  local w = world({ prints = { ["xcodebuild -showComponent"] = '{"status": "installed"}' } })
  check.equal(satisfied(w, options), { satisfied = true })

  w.prints = {}

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing Metal Toolchain" })
end)

test("checks without saving the result when the cache folder can't be written to", function()
  local w = checked_world({ read_only = { "/cache/xcode-checks" } })
  break_tools(w)

  check.fails(function()
    satisfied(w, everything)
  end, "Failed to check what is installed for Xcode 27.2.0 (27B52).")
end)

test("checks again when the saved result is damaged", function()
  local w = checked_world()
  local damaged = 0
  for path, content in pairs(w.files) do
    w.files[path] = content:sub(1, 20)
    damaged = damaged + 1
  end
  check.equal(damaged, 1, "The check should be saved")
  w.runtimes = {}

  check.equal(satisfied(w, everything), { satisfied = false, reason = "missing iOS 27.2 Simulator" })
end)
