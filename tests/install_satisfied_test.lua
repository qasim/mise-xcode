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
  return mac.new(description)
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

  check.equal(satisfied(w, options), { satisfied = false, reason = "missing Metal Toolchain" })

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

test("treats unknown platform names as satisfied so verification does not fail after install", function()
  local w = world()

  check.equal(satisfied(w, { platforms = { "driverKit" } }), { satisfied = true })
end)

test("reports an unlinked install folder as unsatisfied when extras are requested", function()
  local w = world({ paths = { [folder] = "dir" } })

  check.equal(
    satisfied(w, { components = { "metalToolchain" } }),
    { satisfied = false, reason = "Xcode installation is not linked" }
  )
end)
