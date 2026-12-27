-- Text helpers shared by the plugin's modules.

local util = {}

function util.trim(value)
  return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Quotes a value for a POSIX shell, so paths and names with spaces or quotes
-- reach commands as one argument.
function util.shell_quote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

function util.split_lines(value)
  local lines = {}
  for line in tostring(value or ""):gmatch("[^\r\n]+") do
    table.insert(lines, line)
  end
  return lines
end

-- Compares versions such as "26.0" and "27.2" part by part. A build, such as
-- "23A343", isn't newer than any version.
function util.version_is_newer(left, right)
  if not tostring(left):match("^[%d%.]+$") then
    return false
  end
  local left_parts, right_parts = {}, {}
  for part in tostring(left):gmatch("%d+") do
    table.insert(left_parts, tonumber(part))
  end
  for part in tostring(right):gmatch("%d+") do
    table.insert(right_parts, tonumber(part))
  end
  for index = 1, math.max(#left_parts, #right_parts) do
    local left_part, right_part = left_parts[index] or 0, right_parts[index] or 0
    if left_part ~= right_part then
      return left_part > right_part
    end
  end
  return false
end

-- Whether two versions are the same, such as "26" and "26.0".
function util.same_version(left, right)
  local numbers = "^[%d%.]+$"
  return tostring(left):match(numbers) ~= nil
    and tostring(right):match(numbers) ~= nil
    and not util.version_is_newer(left, right)
    and not util.version_is_newer(right, left)
end

-- mise's cache folder, which `mise cache clear` empties.
function util.cache_dir()
  local cache = os.getenv("MISE_CACHE_DIR")
  if cache ~= nil and cache ~= "" then
    return cache
  end
  local xdg = os.getenv("XDG_CACHE_HOME")
  if xdg == nil or xdg == "" then
    xdg = (os.getenv("HOME") or "") .. "/Library/Caches"
  end
  return xdg .. "/mise"
end

return util
