local ttt = require("ttt")
local sys = require("ttt.system")

-- Formats ttt cannot decode itself (PNG, JPEG and GIF open natively).
local EXTENSIONS = {
  "avif", "bmp", "heic", "heif", "ico", "jp2", "jxl", "psd", "tga", "tif", "tiff", "webp",
}

-- Shrink only: ">" keeps smaller images at their natural size.
local MAX_SIDE = 2560
local MAX_BYTES = 60 * 1024 * 1024
local TIMEOUT_MS = 60000

local function basename(path)
  return path:match("([^/\\]+)$") or path
end

local function open_image(path, tab)
  local data, err

  tab.render = function(panel)
    if data then
      panel:image({ data = data, alt = basename(path) })
    elseif err then
      panel:label({ text = err, style = "danger" })
    else
      panel:label({ text = "Loading " .. basename(path) .. "...", style = "muted" })
    end
  end

  -- vipsthumbnail auto-rotates by EXIF and writes the encoded PNG to stdout for a ".png" output spec.
  sys.exec_async("vipsthumbnail", {
    "--size", MAX_SIDE .. "x" .. MAX_SIDE .. ">",
    "--output", ".png",
    path,
  }, { timeout_ms = TIMEOUT_MS, max_output_bytes = MAX_BYTES }, function(result)
    if result.cancelled then
      return
    end
    if result.exit_code == 0 and #result.stdout > 0 then
      data = result.stdout
    else
      local detail = (result.stderr or ""):gsub("%s+$", "")
      if result.timed_out then
        detail = "conversion timed out"
      elseif detail == "" then
        detail = "vipsthumbnail exited with code " .. tostring(result.exit_code)
      end
      err = basename(path) .. ": " .. detail
    end
    if tab.panel then
      tab.panel:redraw()
    end
  end)
end

ttt.register({
  file_handlers = {
    {
      id = "image",
      title = "Image Viewer",
      extensions = EXTENSIONS,
      open = open_image,
    },
  },
})
