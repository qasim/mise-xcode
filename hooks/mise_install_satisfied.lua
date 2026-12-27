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

  local missing = install.missing_extras(developer_dir, options)
  if #missing > 0 then
    return {
      satisfied = false,
      reason = "missing " .. table.concat(missing, ", "),
    }
  end

  return { satisfied = true }
end
