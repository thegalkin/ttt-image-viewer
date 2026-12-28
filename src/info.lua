local sys = require("ttt.system")

local M = {}

local TIMEOUT_MS = 5000
local MAX_OUTPUT_BYTES = 1024 * 1024

local INSTALL_HINT = "install libvips: brew install vips | sudo apt install libvips-tools | sudo pacman -S libvips | winget install libvips.libvips"

-- Formats whose pixels are wider than 8 bits per band.
local HIGH_DEPTH_FORMATS = {
  ushort = true,
  short = true,
  uint = true,
  int = true,
  ulong = true,
  long = true,
  float = true,
  double = true,
}

-- Interpretations implying 16-bit or linear-light (HDR-range) pixels.
local HDR_INTERPRETATIONS = {
  rgb16 = true,
  grey16 = true,
  scrgb = true,
}

local function error_text(result)
  local detail = (result.stderr or ""):gsub("%s+$", "")
  if result.timed_out then
    return "vipsheader timed out"
  end
  if result.exit_code == -1 or detail:find("executable file not found", 1, true) then
    return "vipsheader is not available (" .. detail .. "). " .. INSTALL_HINT
  end
  if detail == "" then
    detail = "vipsheader exited with code " .. tostring(result.exit_code)
  end
  return detail
end

local function parse_fields(stdout)
  local fields = {}
  for line in (stdout .. "\n"):gmatch("(.-)\r?\n") do
    local key, value = line:match("^([%w%-_]+):%s*(.-)%s*$")
    if key and fields[key] == nil then
      fields[key] = value
    end
  end
  return fields
end

local function to_info(fields)
  local width = tonumber(fields.width)
  local height = tonumber(fields.height)
  if not width or not height or width <= 0 or height <= 0 then
    return nil, "vipsheader did not report valid image dimensions"
  end

  local format = fields.format or ""
  local interpretation = fields.interpretation or ""
  local bits = tonumber(fields["bits-per-sample"])

  local hdr = (bits ~= nil and bits > 8)
    or HIGH_DEPTH_FORMATS[format] == true
    or HDR_INTERPRETATIONS[interpretation] == true

  return {
    width = width,
    height = height,
    hdr = hdr,
    format = format,
    interpretation = interpretation,
    bits = bits,
  }
end

function M.fetch(path, cb)
  local handle, start_err = sys.exec_async("vipsheader", { "-a", path }, {
    timeout_ms = TIMEOUT_MS,
    max_output_bytes = MAX_OUTPUT_BYTES,
  }, function(result)
    if result.exit_code ~= 0 then
      cb(nil, error_text(result))
      return
    end
    local info, err = to_info(parse_fields(result.stdout or ""))
    if not info then
      cb(nil, err)
      return
    end
    cb(info, nil)
  end)

  if not handle then
    cb(nil, start_err or "failed to run vipsheader")
    return nil
  end
  return handle
end

return M
