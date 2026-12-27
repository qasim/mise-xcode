local install = require("install")
local xcode = require("xcode")

function PLUGIN:MiseInstallSatisfied(ctx)
  if RUNTIME.osType ~= "darwin" then
    return { satisfied = true }
  end

  local options = ctx.options or {}
  if not install.option_enabled(options.install, true) or install.extras_count(options) == 0 then
    return { satisfied = true }
  end

  local developer_dir = xcode.installed_developer_dir(ctx.path)
  if developer_dir == nil then
    return { satisfied = false, reason = "Xcode installation is not linked" }
  end

  -- When this hook fails, mise shows why as a warning and keeps the install.
  install.require_known_platforms(options)
  local ok, missing = pcall(install.missing_extras, developer_dir, options, ctx.version)
  if not ok then
    -- The tools of an Xcode that isn't set up yet fail. PostInstall sets it up.
    if install.needs_setup(developer_dir) then
      return { satisfied = false, reason = "Xcode is not set up" }
    end
    error(missing, 0)
  end
  if #missing > 0 then
    return {
      satisfied = false,
      reason = "missing " .. table.concat(missing, ", "),
    }
  end

  return { satisfied = true }
end
