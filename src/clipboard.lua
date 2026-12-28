-- Clipboard image copy/paste and export to the formats the viewer handles.
local ttt = require("ttt")
local sys = require("ttt.system")

local M = {}

local PNG_SIG = "\137PNG\r\n\26\n"
local TIMEOUT_MS = 15000
local CONVERT_TIMEOUT_MS = 30000
local MAX_OUTPUT = 64 * 1024 * 1024
local MAX_ERROR_OUTPUT = 1024 * 1024

-- ImageMagick cannot save these; libvips cannot save ICO, PSD or TGA.
local CONVERTERS = {
  webp = "vips",
  heic = "vips",
  heif = "vips",
  avif = "vips",
  bmp = "vips",
  tif = "vips",
  tiff = "vips",
  jp2 = "vips",
  jxl = "vips",
  ico = "magick",
  psd = "magick",
  tga = "magick",
}

local IMAGE_MIMES = {
  "image/png",
  "image/jpeg",
  "image/jpg",
  "image/tiff",
  "image/bmp",
  "image/x-bmp",
  "image/webp",
  "image/heic",
  "image/heif",
  "image/avif",
  "image/gif",
  "image/x-icon",
  "image/vnd.microsoft.icon",
  "image/x-tga",
  "image/vnd.adobe.photoshop",
  "image/jp2",
  "image/jxl",
}

-- Runs an allowlisted binary through sys.exec_async and always calls cb with a
-- result table. A denied binary (non-zero Lua return) becomes a failed result.
local function run(binary, args, opts, cb)
  local ok, handle, err = pcall(sys.exec_async, binary, args, opts, cb)
  if not ok then
    cb({ exit_code = -1, stdout = "", stderr = tostring(handle) })
  elseif not handle then
    cb({ exit_code = -1, stdout = "", stderr = tostring(err or binary .. " failed") })
  end
end

local function err_text(res, fallback)
  local msg = tostring(res.stderr or "")
  if res.timed_out then
    msg = "timed out"
  elseif res.truncated then
    msg = "output limit exceeded"
  end
  msg = msg:gsub("\r\n", "\n"):gsub("^%s+", ""):gsub("%s+$", "")
  if msg == "" then
    msg = (fallback or "failed") .. " (exit " .. tostring(res.exit_code) .. ")"
  end
  if #msg > 500 then
    msg = msg:sub(1, 500) .. "..."
  end
  return msg
end

local function getenv(name)
  if type(sys.env) ~= "function" then
    return ""
  end
  local ok, value = pcall(sys.env, name)
  if ok and type(value) == "string" then
    return value
  end
  return ""
end

-- macOS: JXA talks to NSPasteboard; binary data goes through stdin/stdout.
-- The scripts return nothing (osascript appends a newline to returned values).
local JXA_COPY = [[
ObjC.import('AppKit');
ObjC.import('Foundation');
function run(argv) {
  var pb = $.NSPasteboard.generalPasteboard;
  var data = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile;
  if (!data || data.length === 0) throw new Error('no PNG data on stdin');
  pb.clearContents;
  if (!pb.setDataForType(data, 'public.png')) throw new Error('failed to write PNG to clipboard');
}
]]

local JXA_PASTE = [[
ObjC.import('AppKit');
ObjC.import('Foundation');
function run(argv) {
  var pb = $.NSPasteboard.generalPasteboard;
  var types = ObjC.deepUnwrap(pb.types) || [];
  var prefs = ['public.png', 'public.tiff', 'public.bmp', 'com.microsoft.bmp', 'public.jpeg', 'public.heic', 'public.avif', 'public.webp', 'public.image'];
  for (var i = 0; i < prefs.length; i++) {
    if (types.indexOf(prefs[i]) >= 0) {
      var data = pb.dataForType(prefs[i]);
      if (data && data.length > 0) {
        $.NSFileHandle.fileHandleWithStandardOutput.writeData(data);
        return;
      }
    }
  }
  throw new Error('clipboard has no image');
}
]]

local function mac_copy(png, cb)
  run("osascript", { "-l", "JavaScript", "-e", JXA_COPY }, {
    stdin = png,
    timeout_ms = TIMEOUT_MS,
    max_output_bytes = MAX_ERROR_OUTPUT,
  }, function(res)
    if res.exit_code == 0 then
      cb(true)
    else
      cb(false, err_text(res, "osascript failed"))
    end
  end)
end

local function mac_paste(cb)
  run("osascript", { "-l", "JavaScript", "-e", JXA_PASTE }, {
    timeout_ms = TIMEOUT_MS,
    max_output_bytes = MAX_OUTPUT,
  }, function(res)
    if res.exit_code ~= 0 then
      return cb(nil, err_text(res, "osascript failed"))
    end
    if #res.stdout == 0 then
      return cb(nil, "clipboard has no image")
    end
    cb(res.stdout)
  end)
end

local function split_lines(text)
  local out = {}
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    line = line:gsub("^%s+", ""):gsub("%s+$", "")
    if line ~= "" then
      out[#out + 1] = line
    end
  end
  return out
end

local function pick_mime(types)
  local seen = {}
  for _, t in ipairs(types) do
    seen[t] = true
  end
  for _, preferred in ipairs(IMAGE_MIMES) do
    if seen[preferred] then
      return preferred
    end
  end
  for _, t in ipairs(types) do
    if t:match("^image/") then
      return t
    end
  end
  return nil
end

-- Linux: Wayland (wl-copy/wl-paste), X11 (xclip) as fallback.
local function wayland_copy(png, cb)
  run("wl-copy", { "--type", "image/png" }, {
    stdin = png,
    timeout_ms = TIMEOUT_MS,
    max_output_bytes = MAX_ERROR_OUTPUT,
  }, function(res)
    if res.exit_code == 0 then
      cb(true)
    else
      cb(false, err_text(res, "wl-copy failed"))
    end
  end)
end

local function xclip_copy(png, cb)
  run("xclip", { "-selection", "clipboard", "-t", "image/png", "-i" }, {
    stdin = png,
    timeout_ms = TIMEOUT_MS,
    max_output_bytes = MAX_ERROR_OUTPUT,
  }, function(res)
    if res.exit_code == 0 then
      cb(true)
    else
      cb(false, err_text(res, "xclip failed"))
    end
  end)
end

local function wayland_paste(cb)
  run("wl-paste", { "--list-types" }, {
    timeout_ms = TIMEOUT_MS,
    max_output_bytes = MAX_ERROR_OUTPUT,
  }, function(res)
    if res.exit_code ~= 0 then
      return cb(nil, err_text(res, "wl-paste failed"))
    end
    local mime = pick_mime(split_lines(res.stdout))
    if not mime then
      return cb(nil, "clipboard has no image")
    end
    run("wl-paste", { "--no-newline", "--type", mime }, {
      timeout_ms = TIMEOUT_MS,
      max_output_bytes = MAX_OUTPUT,
    }, function(r2)
      if r2.exit_code ~= 0 then
        return cb(nil, err_text(r2, "wl-paste failed"))
      end
      if #r2.stdout == 0 then
        return cb(nil, "clipboard has no image")
      end
      cb(r2.stdout)
    end)
  end)
end

local function xclip_paste(cb)
  run("xclip", { "-selection", "clipboard", "-t", "TARGETS", "-o" }, {
    timeout_ms = TIMEOUT_MS,
    max_output_bytes = MAX_ERROR_OUTPUT,
  }, function(res)
    if res.exit_code ~= 0 then
      return cb(nil, err_text(res, "xclip failed"))
    end
    local mime = pick_mime(split_lines(res.stdout))
    if not mime then
      return cb(nil, "clipboard has no image")
    end
    run("xclip", { "-selection", "clipboard", "-t", mime, "-o" }, {
      timeout_ms = TIMEOUT_MS,
      max_output_bytes = MAX_OUTPUT,
    }, function(r2)
      if r2.exit_code ~= 0 then
        return cb(nil, err_text(r2, "xclip failed"))
      end
      if #r2.stdout == 0 then
        return cb(nil, "clipboard has no image")
      end
      cb(r2.stdout)
    end)
  end)
end

local function linux_order()
  local wayland = getenv("WAYLAND_DISPLAY")
  local session = getenv("XDG_SESSION_TYPE"):lower()
  local display = getenv("DISPLAY")
  if wayland ~= "" or session == "wayland" then
    return { "wayland", "x11" }
  end
  if display ~= "" or session == "x11" then
    return { "x11", "wayland" }
  end
  return { "wayland", "x11" }
end

local function linux_copy(png, cb)
  local impl = { wayland = wayland_copy, x11 = xclip_copy }
  local order = linux_order()
  local last_err = "clipboard copy failed"
  local function attempt(i)
    if i > #order then
      return cb(false, last_err)
    end
    impl[order[i]](png, function(ok, err)
      if ok then
        return cb(true)
      end
      last_err = err or last_err
      attempt(i + 1)
    end)
  end
  attempt(1)
end

local function linux_paste(cb)
  local impl = { wayland = wayland_paste, x11 = xclip_paste }
  local order = linux_order()
  local last_err = "clipboard has no image"
  local function attempt(i)
    if i > #order then
      return cb(nil, last_err)
    end
    impl[order[i]](function(bytes, err)
      if bytes then
        return cb(bytes)
      end
      if err == "clipboard has no image" then
        return cb(nil, err)
      end
      last_err = err or last_err
      attempt(i + 1)
    end)
  end
  attempt(1)
end

-- Windows: PowerShell runs as UTF-16LE -EncodedCommand; image bytes travel as
-- base64 on stdin/stdout, so no binary or shell quoting is involved.
local PS_COPY = [=[
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$b64 = [Console]::In.ReadToEnd()
$bytes = [Convert]::FromBase64String($b64)
$ms = New-Object System.IO.MemoryStream(,$bytes)
$img = [System.Drawing.Image]::FromStream($ms)
$data = New-Object System.Windows.Forms.DataObject
$data.SetData([System.Windows.Forms.DataFormats]::Bitmap, $true, $img)
$data.SetData('PNG', $false, $bytes)
[System.Windows.Forms.Clipboard]::SetDataObject($data, $true)
]=]

local PS_PASTE = [=[
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$data = [System.Windows.Forms.Clipboard]::GetDataObject()
if ($null -eq $data) { [Console]::Error.WriteLine('clipboard has no image'); exit 1 }
$bytes = $null
if ($data.GetDataPresent('PNG')) {
  $raw = $data.GetData('PNG')
  if ($raw -is [System.IO.MemoryStream]) { $bytes = $raw.ToArray() }
  elseif ($raw -is [byte[]]) { $bytes = $raw }
  elseif ($raw -is [System.Drawing.Image]) {
    $ms = New-Object System.IO.MemoryStream
    $raw.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bytes = $ms.ToArray()
  }
}
if ($null -eq $bytes -or $bytes.Length -eq 0) {
  $img = [System.Windows.Forms.Clipboard]::GetImage()
  if ($null -eq $img) { [Console]::Error.WriteLine('clipboard has no image'); exit 1 }
  $ms = New-Object System.IO.MemoryStream
  $img.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  $bytes = $ms.ToArray()
}
[Console]::Out.Write([Convert]::ToBase64String($bytes))
]=]

local function ps_command(script)
  local chars = {}
  for i = 1, #script do
    chars[#chars + 1] = script:sub(i, i) .. "\0"
  end
  return crypto.base64_encode(table.concat(chars))
end

local function windows_copy(png, cb)
  run("powershell", { "-NoProfile", "-NonInteractive", "-STA", "-EncodedCommand", ps_command(PS_COPY) }, {
    stdin = crypto.base64_encode(png),
    timeout_ms = TIMEOUT_MS,
    max_output_bytes = MAX_ERROR_OUTPUT,
  }, function(res)
    if res.exit_code == 0 then
      cb(true)
    else
      cb(false, err_text(res, "PowerShell failed"))
    end
  end)
end

local function windows_paste(cb)
  run("powershell", { "-NoProfile", "-NonInteractive", "-STA", "-EncodedCommand", ps_command(PS_PASTE) }, {
    timeout_ms = TIMEOUT_MS,
    max_output_bytes = MAX_OUTPUT,
  }, function(res)
    if res.exit_code ~= 0 then
      return cb(nil, err_text(res, "PowerShell failed"))
    end
    local text = tostring(res.stdout or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then
      return cb(nil, "clipboard has no image")
    end
    local bytes, err = crypto.base64_decode(text)
    if not bytes then
      return cb(nil, "invalid clipboard image data: " .. tostring(err))
    end
    if #bytes == 0 then
      return cb(nil, "clipboard has no image")
    end
    cb(bytes)
  end)
end

-- ImageMagick needs an explicit format for some formats (TGA, ICO, PSD, ...)
-- when reading from stdin, and frame [0] so multi-frame input (PSD layers,
-- ICO sizes) writes one image; libvips sniffs stdin itself.
local function tga_like(data)
  if #data < 18 then
    return false
  end
  local cmap, kind = data:byte(2, 3)
  local bpp = data:byte(17)
  local w = data:byte(13) + data:byte(14) * 256
  local h = data:byte(15) + data:byte(16) * 256
  if cmap ~= 0 and cmap ~= 1 then
    return false
  end
  if kind ~= 1 and kind ~= 2 and kind ~= 3 and kind ~= 9 and kind ~= 10 and kind ~= 11 then
    return false
  end
  if w == 0 or h == 0 then
    return false
  end
  return bpp == 8 or bpp == 15 or bpp == 16 or bpp == 24 or bpp == 32
end

local function magick_input(data)
  if data:sub(1, 8) == PNG_SIG then
    return "PNG:-[0]"
  end
  if data:sub(1, 3) == "\255\216\255" then
    return "JPEG:-[0]"
  end
  if data:sub(1, 2) == "BM" then
    return "BMP:-[0]"
  end
  if data:sub(1, 4) == "II*\0" or data:sub(1, 4) == "MM\0*" then
    return "TIFF:-[0]"
  end
  if data:sub(1, 4) == "RIFF" and data:sub(9, 12) == "WEBP" then
    return "WEBP:-[0]"
  end
  if data:sub(1, 4) == "8BPS" then
    return "PSD:-[0]"
  end
  if (data:sub(1, 4) == "\0\0\1\0" or data:sub(1, 4) == "\0\0\2\0") and data:sub(5, 6) ~= "\0\0" then
    return "ICO:-[0]"
  end
  if data:sub(1, 3) == "GIF" then
    return "GIF:-[0]"
  end
  if data:sub(1, 4) == "qoif" then
    return "QOI:-[0]"
  end
  if data:sub(1, 12) == "\0\0\0\12jP  \r\n\135\n" then
    return "JP2:-[0]"
  end
  if data:sub(1, 12) == "\0\0\0\12JXL \r\n\135\n" then
    return "JXL:-[0]"
  end
  if data:sub(5, 8) == "ftyp" then
    local brand = data:sub(9, 12)
    if brand == "avif" or brand == "avis" then
      return "AVIF:-[0]"
    end
    return "HEIC:-[0]"
  end
  if tga_like(data) then
    return "TGA:-[0]"
  end
  return "-"
end

function M.copy_png(png_bytes, cb)
  cb = cb or function() end
  if type(png_bytes) ~= "string" or #png_bytes < 8 or png_bytes:sub(1, 8) ~= PNG_SIG then
    return cb(false, "invalid PNG data")
  end
  local os = ttt.platform()
  if os == "darwin" then
    return mac_copy(png_bytes, cb)
  elseif os == "linux" then
    return linux_copy(png_bytes, cb)
  elseif os == "windows" then
    return windows_copy(png_bytes, cb)
  end
  cb(false, "unsupported platform: " .. tostring(os))
end

function M.paste(cb)
  cb = cb or function() end
  local os = ttt.platform()
  if os == "darwin" then
    return mac_paste(cb)
  elseif os == "linux" then
    return linux_paste(cb)
  elseif os == "windows" then
    return windows_paste(cb)
  end
  cb(nil, "unsupported platform: " .. tostring(os))
end

local function convert_magick(image_bytes, target_path, e, cb)
  local input = magick_input(image_bytes)
  run("magick", { input, "null:" }, {
    stdin = image_bytes,
    timeout_ms = CONVERT_TIMEOUT_MS,
    max_output_bytes = MAX_ERROR_OUTPUT,
  }, function(res)
    if res.exit_code == 0 then
      run("magick", { input, target_path }, {
        stdin = image_bytes,
        timeout_ms = CONVERT_TIMEOUT_MS,
        max_output_bytes = MAX_ERROR_OUTPUT,
      }, function(r2)
        if r2.exit_code == 0 then
          cb(true)
        else
          cb(false, err_text(r2, "conversion to " .. e .. " failed"))
        end
      end)
      return
    end
    -- ImageMagick may lack a decode delegate (JXL, JP2); let libvips decode
    -- to PNG in memory and feed that to ImageMagick.
    run("vips", { "copy", "stdin", ".png" }, {
      stdin = image_bytes,
      timeout_ms = CONVERT_TIMEOUT_MS,
      max_output_bytes = MAX_OUTPUT,
    }, function(vr)
      if vr.exit_code ~= 0 or #vr.stdout == 0 then
        return cb(false, "cannot decode image: " .. err_text(res, "magick failed"))
      end
      run("magick", { "PNG:-[0]", target_path }, {
        stdin = vr.stdout,
        timeout_ms = CONVERT_TIMEOUT_MS,
        max_output_bytes = MAX_ERROR_OUTPUT,
      }, function(r2)
        if r2.exit_code == 0 then
          cb(true)
        else
          cb(false, err_text(r2, "conversion to " .. e .. " failed"))
        end
      end)
    end)
  end)
end

function M.write_as(image_bytes, target_path, ext, cb)
  cb = cb or function() end
  if type(image_bytes) ~= "string" or #image_bytes == 0 then
    return cb(false, "empty image data")
  end
  if type(target_path) ~= "string" or target_path == "" then
    return cb(false, "missing target path")
  end
  local e = type(ext) == "string" and ext:gsub("^%.", ""):lower() or ""
  local tool = CONVERTERS[e]
  if not tool then
    return cb(false, "unsupported extension: " .. tostring(ext))
  end
  if tool == "magick" then
    return convert_magick(image_bytes, target_path, e, cb)
  end

  run("vips", { "avg", "stdin" }, {
    stdin = image_bytes,
    timeout_ms = CONVERT_TIMEOUT_MS,
    max_output_bytes = MAX_ERROR_OUTPUT,
  }, function(res)
    if res.exit_code ~= 0 then
      return cb(false, "cannot decode image: " .. err_text(res, "vips failed"))
    end
    run("vips", { "copy", "stdin", target_path }, {
      stdin = image_bytes,
      timeout_ms = CONVERT_TIMEOUT_MS,
      max_output_bytes = MAX_ERROR_OUTPUT,
    }, function(r2)
      if r2.exit_code == 0 then
        cb(true)
      else
        cb(false, err_text(r2, "conversion to " .. e .. " failed"))
      end
    end)
  end)
end
return M
