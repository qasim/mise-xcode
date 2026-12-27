-- Downloading simulators older than iOS 26, which Xcode 27 doesn't find in
-- Apple's list by itself.

local check = require("support.check")
local mac = require("support.mac")
local test = check.test

local app = "/Applications/Xcode-27.2.0.app"
local folder = "/Users/me/.local/share/mise/installs/xcode/27.2.0"

-- Entries as Apple lists them: betas have their release's version, and only
-- entries for iOS 26 and later have architectures.
local function apple_list()
  return {
    { platform = "tvOS", version = "17.5", build = "21L569" },
    { platform = "iOS", version = "16.4", build = "20E247", max_xcode = "26.99.0", max_macos = "26.99.0" },
    { platform = "iOS", version = "14.5", build = "18E182", max_macos = "13.3.99" },
    { platform = "iOS", version = "17.5", build = "21F5058d", name = "iOS 17.5 beta Simulator Runtime" },
    { platform = "iOS", version = "17.5", build = "21F79" },
    { platform = "iOS", version = "18.0", build = "22A5346a", name = "iOS 18 Release Candidate Simulator Runtime" },
    { platform = "iOS", version = "18.0", build = "22A3351" },
    { platform = "iOS", version = "26.0", build = "23A343", architectures = '["arm64","x86_64"]' },
    { platform = "iOS", version = "26.0", build = "23A343", architectures = '["arm64"]' },
  }
end

local function world(overrides)
  local description = {
    apps = {
      [app] = {
        build = "27B52",
        sdks = {
          iphoneos = { version = "27.2", runtime = "24B8117" },
          appletvos = { version = "27.2", runtime = "24J8110" },
        },
      },
    },
    paths = { [folder] = { target = app .. "/Contents/Developer" } },
    simulators = apple_list(),
  }
  for key, value in pairs(overrides or {}) do
    description[key] = value
  end
  return mac.new(description)
end

local function install(w, platform, version)
  w:hook("PostInstall", {
    sdkInfo = { xcode = { version = version or "27.2.0", path = folder } },
    options = { platforms = { platform } },
  })
end

local function satisfied(w, platform)
  return w:hook("MiseInstallSatisfied", {
    version = "27.2.0",
    path = folder,
    options = { platforms = { platform } },
  })
end

test("installs a simulator from before Apple listed architectures, then is satisfied", function()
  local w = world()

  install(w, "iOS@17.5")

  check.lines(w.transcript, {
    "> (1/1) Downloading iOS 17.5 Simulator",
    "$ xcodebuild -downloadPlatform iOS -buildVersion 21F79 -architectureVariant universal",
    "> (1/1) Installed iOS 17.5 Simulator",
  })
  check.equal(satisfied(w, "iOS@17.5"), { satisfied = true })
end)

test("installs the release, not a beta or another platform with the same version", function()
  for platform, build in pairs({
    ["iOS@17.5"] = "21F79",
    ["iOS@18"] = "22A3351",
    ["tvOS@17.5"] = "21L569",
    -- A build names a beta exactly.
    ["iOS@21F5058d"] = "21F5058d",
  }) do
    local w = world()

    install(w, platform)

    check.equal(w.runtimes[1].build, build, platform)
  end
end)

test("downloads a simulator that has architectures as xcodebuild does by itself", function()
  local w = world()

  install(w, "iOS@26.0")

  check.lines(w.transcript, {
    "> (1/1) Downloading iOS 26.0 Simulator",
    "$ xcodebuild -downloadPlatform iOS -buildVersion 26.0",
    "> (1/1) Installed iOS 26.0 Simulator",
  })
end)

test("leaves an earlier Xcode, which finds older simulators itself, to do so", function()
  local w = world()
  w.apps[app].build = "17F42"

  install(w, "iOS@17.5", "26.6.0")

  check.lines(w.transcript, {
    "> (1/1) Downloading iOS 17.5 Simulator",
    "$ xcodebuild -downloadPlatform iOS -buildVersion 17.5",
    "> (1/1) Installed iOS 17.5 Simulator",
  })
end)

test("says which Xcode or macOS a simulator needs instead of downloading it", function()
  for platform, message in pairs({
    ["iOS@16.4"] = "Cannot install iOS 16.4 Simulator with Xcode 27.2.0 (27B52): it needs Xcode 26 or earlier.\nChange its version in `platforms`.",
    ["iOS@14.5"] = "Cannot install iOS 14.5 Simulator with Xcode 27.2.0 (27B52): it needs macOS 13.3 or earlier.\nChange its version in `platforms`.",
  }) do
    local w = world()

    check.equal(
      check.fails(function()
        install(w, platform)
      end, "Cannot install"),
      message
    )
    check.lines(w.transcript, {})
  end
end)

test("lets xcodebuild say why when Apple doesn't list a simulator", function()
  local w = world()

  local message = check.fails(function()
    install(w, "iOS@17.9")
  end, "Failed to download iOS 17.9 Simulator.")

  check.equal(message, "Failed to download iOS 17.9 Simulator.\nRun `mise install` to try again.")
  check.equal(w.transcript[#w.transcript], "> iOS 17.9 is not available for download.")
end)

test("still downloads a simulator when Apple's list can't be read", function()
  local w = world({ simulators = false })

  install(w, "iOS@26.0")

  check.equal(satisfied(w, "iOS@26.0"), { satisfied = true })
end)

test("leaves no temporary files behind, whether the download works or not", function()
  for _, platform in ipairs({ "iOS@17.5", "iOS@26.0", "iOS@17.9", "iOS@16.4" }) do
    local w = world()

    pcall(install, w, platform)

    check.equal(w:temporary_files(), {}, platform)
  end
  local w = world({ simulators = false })
  install(w, "iOS@26.0")
  check.equal(w:temporary_files(), {}, "without Apple's list")
end)
