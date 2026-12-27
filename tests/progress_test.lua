local check = require("support.check")
local util = require("lib.util")

-- Run the same filter that reads xcodebuild's output during first launch.
local function packages(input)
  local command = "printf '%s' "
    .. util.shell_quote(input)
    .. " | /usr/bin/perl lib/progress.pl 'Installing packages' '(3/3) ' xcode"
  local pipe = assert(io.popen(command))
  local lines = {}
  for line in pipe:lines() do
    table.insert(lines, line)
  end
  pipe:close()
  return lines
end

check.test("reports each milestone and completion on a single dotted installer line", function()
  check.lines(packages("Install Started\n1%.........20.........40.........60.........80.......Install Succeeded\n"), {
    "mise [xcode] (3/3) Installing packages: 1%",
    "mise [xcode] (3/3) Installing packages: 20%",
    "mise [xcode] (3/3) Installing packages: 40%",
    "mise [xcode] (3/3) Installing packages: 60%",
    "mise [xcode] (3/3) Installing packages: 80%",
    "mise [xcode] (3/3) Installing packages: 100%",
  })
end)

check.test("shows an installer error following the progress dots without reporting completion", function()
  check.lines(packages("Install Started\n1%.........20....Install Failed: not enough disk space\n"), {
    "mise [xcode] (3/3) Installing packages: 1%",
    "mise [xcode] (3/3) Installing packages: 20%",
    "mise [xcode] (3/3) Install Failed: not enough disk space",
  })
end)

check.test("waits for success even when the package bar reaches 100%", function()
  check.lines(
    packages("Install Started\r\n1%.........20.........40.........60.........80.........100%\r\nInstall Failed\r\n"),
    {
      "mise [xcode] (3/3) Installing packages: 1%",
      "mise [xcode] (3/3) Installing packages: 20%",
      "mise [xcode] (3/3) Installing packages: 40%",
      "mise [xcode] (3/3) Installing packages: 60%",
      "mise [xcode] (3/3) Installing packages: 80%",
      "mise [xcode] (3/3) Install Failed",
    }
  )
end)

check.test("shows only the installer's errors, as the plugin says the rest", function()
  check.lines(
    packages(
      "installer: Package name is Xcode System Resources\n"
        .. "installer: Upgrading at base path /\n"
        .. "installer: The upgrade was successful.\n"
        .. "installer: Installing at base path /\n"
        .. "installer: The install was successful.\n"
        .. "installer: The install failed (The Installer encountered an error.)\n"
    ),
    { "mise [xcode] (3/3) installer: The install failed (The Installer encountered an error.)" }
  )
end)
