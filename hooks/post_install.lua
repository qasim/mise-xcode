local install = require("install")
local xcode = require("xcode")

-- mise runs this after PreInstall for a new install, and alone to repair one
-- that MiseInstallSatisfied says is missing something.
function PLUGIN:PostInstall(ctx)
  local sdk = ctx.sdkInfo[PLUGIN.name]
  local options = ctx.options or {}
  local developer_dir = xcode.installed_developer_dir(sdk.path)
  if developer_dir == nil then
    local search_path = options.search_path or "/"
    local release = xcode.release_for_version(sdk.version)
    developer_dir = xcode.require_developer_dir(release, search_path, xcode.install_dir(options))
    xcode.write_developer_dir_install(sdk.path, developer_dir)
  end

  if install.option_enabled(options.install, true) and not install.is_prepared(developer_dir) then
    local build = install.developer_dir_build(developer_dir)
    local total = install.extras_count(options) + (install.needs_setup(developer_dir) and 1 or 0)
    install.prepare(developer_dir, options, sdk.version, build, install.new_steps(total), false)
  end
end
