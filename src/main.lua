local ttt = require("ttt")
local sys = require("ttt.system")

-- Formats ttt cannot decode itself (PNG, JPEG and GIF open natively).
local EXTENSIONS = {
  "avif", "bmp", "heic", "heif", "ico", "jp2", "jxl", "psd", "tga", "tif", "tiff", "webp",
}

-- Decode once at up to 4096 px; every view is rendered from this base in memory.
local BASE_MAX = 4096
local MAX_BYTES = 60 * 1024 * 1024
local TIMEOUT_MS = 30000

local ZOOM_STEP = 1.25
local MIN_ZOOM = 0.25
local MAX_ZOOM = 8

-- The same Nerd Font image glyph ttt uses for image files (U+E60D).
local IMAGE_GLYPH = "\238\152\141"

local PREVIEW_HINT = "text preview requires ImageMagick (magick): brew install imagemagick | apt install imagemagick | pacman -S imagemagick | winget install ImageMagick.ImageMagick"

local function basename(path)
  return path:match("([^/\\]+)$") or path
end

local function be32(data, i)
  local a, b, c, d = data:byte(i, i + 3)
  return ((a * 256 + b) * 256 + c) * 256 + d
end

local function png_dimensions(data)
  if #data < 24 or data:sub(2, 4) ~= "PNG" then
    return nil
  end
  return be32(data, 17), be32(data, 21)
end

local INSTALL_HINT = "install libvips: brew install vips | sudo apt install libvips-tools | sudo pacman -S libvips | winget install libvips.libvips"

local function error_text(binary, result)
  local detail = (result.stderr or ""):gsub("%s+$", "")
  if result.timed_out then
    return "conversion timed out"
  end
  if result.exit_code == -1 or detail:find("executable file not found", 1, true) then
    return binary .. " is not available (" .. detail .. "). " .. INSTALL_HINT
  end
  if detail == "" then
    detail = binary .. " exited with code " .. tostring(result.exit_code)
  end
  return detail
end

local function status_text(st)
  local parts = { IMAGE_GLYPH .. " " .. st.format }
  if st.info then
    parts[#parts + 1] = tostring(st.info.width) .. "×" .. tostring(st.info.height)
    if st.info.hdr then
      parts[#parts + 1] = "HDR"
    end
  end
  parts[#parts + 1] = tostring(math.floor(st.zoom * 100 + 0.5)) .. "%"
  if st.rot ~= 0 then
    parts[#parts + 1] = "rot " .. (st.rot * 90) .. "°"
  end
  if st.mirror then
    parts[#parts + 1] = "mirror"
  end
  return table.concat(parts, "  ")
end

local function graphics_available()
  local g = ttt.graphics()
  return g.protocol == "kitty" and g.cell_w > 0 and g.cell_h > 0
end

local function redraw_panel(st)
  if st.tab.panel then
    st.tab.panel:redraw()
  end
end

local function cancel_pending(st)
  if st.handle then
    local handle = st.handle
    st.handle = nil
    handle:cancel()
  end
end

local function cancel_preview(st)
  if st.preview_handle then
    local handle = st.preview_handle
    st.preview_handle = nil
    handle:cancel()
  end
end

local function parse_ppm(data)
  if type(data) ~= "string" or data:sub(1, 2) ~= "P6" then
    return nil
  end
  local i = 3
  local function token()
    while true do
      while i <= #data and data:sub(i, i):match("%s") do
        i = i + 1
      end
      if data:sub(i, i) == "#" then
        while i <= #data and data:sub(i, i) ~= "\n" do
          i = i + 1
        end
      else
        break
      end
    end
    local start = i
    while i <= #data and not data:sub(i, i):match("%s") do
      i = i + 1
    end
    return data:sub(start, i - 1)
  end

  local w = tonumber(token())
  local h = tonumber(token())
  local maxv = tonumber(token())
  if i <= #data and data:sub(i, i):match("%s") then
    i = i + 1
  end
  if not w or not h or w < 1 or h < 1 or maxv ~= 255 or #data - i + 1 < w * h * 3 then
    return nil
  end
  return data:sub(i, i + w * h * 3 - 1), w, h
end

local function color_style(r, g, b, n)
  r, g, b = r / n, g / n, b / n
  local mx = math.max(r, g, b)
  local mn = math.min(r, g, b)
  local sat = mx > 0 and (mx - mn) / mx or 0
  if mx < 40 then
    return "muted"
  end
  if sat < 0.16 then
    return mx > 150 and "default" or "muted"
  end
  local span = mx - mn
  local h
  if mx == r then
    h = ((g - b) / span) % 6
  elseif mx == g then
    h = (b - r) / span + 2
  else
    h = (r - g) / span + 4
  end
  h = h * 60
  if h >= 330 or h < 15 then
    return "danger"
  elseif h < 45 then
    return "syntax_string"
  elseif h < 70 then
    return "warning"
  elseif h < 165 then
    return "success"
  elseif h < 200 then
    return "syntax_type"
  elseif h < 255 then
    return "syntax_keyword"
  end
  return "syntax_control"
end

local function dither_braille(pixels, sw, sh, cols, rows, max_dw, max_dh)
  local count = sw * sh
  local lum = {}
  for k = 1, count do
    local p = (k - 1) * 3 + 1
    lum[k] = 0.299 * pixels:byte(p) + 0.587 * pixels:byte(p + 1) + 0.114 * pixels:byte(p + 2)
  end
  local bits = {}
  local x0 = math.floor((max_dw - sw) / 2)
  local y0 = math.floor((max_dh - sh) / 2)
  for y = 0, sh - 1 do
    for x = 0, sw - 1 do
      local idx = y * sw + x + 1
      local old = lum[idx]
      local on = old >= 128 and 1 or 0
      local err = old - (on == 1 and 255 or 0)
      lum[idx] = on == 1 and 255 or 0
      bits[(y0 + y) * max_dw + (x0 + x)] = on
      if x + 1 < sw then
        lum[idx + 1] = lum[idx + 1] + err * 7 / 16
      end
      if y + 1 < sh then
        if x > 0 then
          lum[idx + sw - 1] = lum[idx + sw - 1] + err * 3 / 16
        end
        lum[idx + sw] = lum[idx + sw] + err * 5 / 16
        if x + 1 < sw then
          lum[idx + sw + 1] = lum[idx + sw + 1] + err * 1 / 16
        end
      end
    end
  end

  local rows_out = {}
  for cy = 0, rows - 1 do
    local row = {}
    local dy = cy * 4
    for cx = 0, cols - 1 do
      local b = 0
      local r, g, bl, n = 0, 0, 0, 0
      local dx = cx * 2
      local function dot(ox, oy, bit)
        if bits[(dy + oy) * max_dw + (dx + ox)] == 1 then
          b = b + bit
          local sx = dx + ox - x0
          local sy = dy + oy - y0
          if sx >= 0 and sx < sw and sy >= 0 and sy < sh then
            local p = (sy * sw + sx) * 3 + 1
            r = r + pixels:byte(p)
            g = g + pixels:byte(p + 1)
            bl = bl + pixels:byte(p + 2)
            n = n + 1
          end
        end
      end
      dot(0, 0, 0x01)
      dot(0, 1, 0x02)
      dot(0, 2, 0x04)
      dot(0, 3, 0x40)
      dot(1, 0, 0x08)
      dot(1, 1, 0x10)
      dot(1, 2, 0x20)
      dot(1, 3, 0x80)
      if b ~= 0 then
        local cp = 0x2800 + b
        row[cx + 1] = {
          ch = string.char(
            0xE0 + math.floor(cp / 4096),
            0x80 + (math.floor(cp / 64) % 64),
            0x80 + (cp % 64)
          ),
          style = n > 0 and color_style(r, g, bl, n) or "default",
        }
      end
    end
    rows_out[#rows_out + 1] = row
  end
  return rows_out
end

local function preview_grid(st, cols, rows)
  local avail_cols = cols
  local avail_rows = rows - 1
  if avail_cols < 1 or avail_rows < 1 then
    return nil
  end
  local max_dw = avail_cols * 2
  local max_dh = avail_rows * 4
  local w, h = st.width, st.height
  if st.rot % 2 == 1 then
    w, h = h, w
  end
  local ratio = 1
  local g = ttt.graphics()
  if g.cell_w and g.cell_w > 0 and g.cell_h and g.cell_h > 0 then
    ratio = (2 * g.cell_w) / g.cell_h
    if ratio <= 0 then
      ratio = 1
    end
  end
  local aspect = (w / h) / ratio
  local sw = max_dw
  local sh = math.floor(max_dw / aspect + 0.5)
  if sh > max_dh then
    sh = max_dh
    sw = math.floor(max_dh * aspect + 0.5)
  end
  sw = math.max(2, math.min(max_dw, sw))
  sh = math.max(4, math.min(max_dh, sh))
  sw = sw - (sw % 2)
  sh = sh - (sh % 4)
  if sw < 2 then
    sw = 2
  end
  if sh < 4 then
    sh = 4
  end
  return sw, sh, max_dw, max_dh, avail_cols, avail_rows
end

local function ensure_preview(st, cols, rows)
  if not st.base then
    return
  end
  local sw, sh, max_dw, max_dh, avail_cols, avail_rows = preview_grid(st, cols, rows)
  if not sw then
    return
  end
  local key = string.format("%d:%s:%d:%d", st.rot, tostring(st.mirror), cols, rows)
  if st.preview_key == key or st.preview_pending_key == key or st.preview_failed == key then
    return
  end
  cancel_preview(st)
  st.preview_gen = (st.preview_gen or 0) + 1
  local gen = st.preview_gen
  st.preview_pending_key = key
  st.preview_error = nil

  local args = { "PNG:-" }
  if st.rot ~= 0 then
    args[#args + 1] = "-rotate"
    args[#args + 1] = tostring(st.rot * 90)
  end
  if st.mirror then
    args[#args + 1] = "-flop"
  end
  args[#args + 1] = "-resize"
  args[#args + 1] = sw .. "x" .. sh .. "!"
  args[#args + 1] = "-type"
  args[#args + 1] = "TrueColor"
  args[#args + 1] = "-depth"
  args[#args + 1] = "8"
  args[#args + 1] = "ppm:-"

  local handle = sys.exec_async("magick", args, {
    stdin = st.base,
    timeout_ms = 10000,
    max_output_bytes = 8 * 1024 * 1024,
  }, function(result)
    if st.preview_gen ~= gen or result ~= nil and result.cancelled then
      return
    end
    st.preview_handle = nil
    st.preview_pending_key = nil
    if not result or result.exit_code ~= 0 then
      local detail = result and (result.stderr or ""):gsub("%s+$", "") or "empty result"
      if not result or result.exit_code == -1 or detail:find("executable file not found", 1, true) then
        st.preview_error = "text preview needs ImageMagick (magick): " .. detail .. ". " .. PREVIEW_HINT
      else
        st.preview_error = "text preview failed: " .. (detail ~= "" and detail or ("magick exited with code " .. tostring(result.exit_code)))
      end
      st.preview_failed = key
      redraw_panel(st)
      return
    end
    local pixels, pw, ph = parse_ppm(result.stdout)
    if not pixels then
      st.preview_error = "text preview failed: invalid PPM output"
      st.preview_failed = key
      redraw_panel(st)
      return
    end
    st.preview_rows = dither_braille(pixels, pw, ph, avail_cols, avail_rows, max_dw, max_dh)
    st.preview_key = key
    st.preview_failed = nil
    st.preview_error = nil
    redraw_panel(st)
  end)
  if st.preview_gen == gen then
    st.preview_handle = handle
  else
    handle:cancel()
  end
end

local function oriented_size(st)
  if st.rot % 2 == 1 then
    return st.height, st.width
  end
  return st.width, st.height
end

local function viewport_pixels(st)
  local g = ttt.graphics()
  if g.protocol ~= "kitty" or g.cell_w <= 0 or g.cell_h <= 0 then
    return nil
  end
  local cols = st.cols or 0
  local rows = (st.rows or 0) - 1 -- toolbar row
  if cols <= 0 or rows <= 0 then
    return nil
  end
  return cols * g.cell_w, rows * g.cell_h
end

-- Builds the vips pipeline from the decoded base PNG to the picture shown in the tab.
local function build_plan(st)
  local W, H = oriented_size(st)
  local steps = {}
  if st.rot ~= 0 then
    steps[#steps + 1] = { op = "rot", args = { "d" .. (st.rot * 90) } }
  end
  if st.mirror then
    steps[#steps + 1] = { op = "flip", args = { "horizontal" } }
  end

  local key = string.format("%d:%s", st.rot, tostring(st.mirror))
  local vw, vh = viewport_pixels(st)
  if vw and vh then
    key = key .. string.format(":%.4f:%dx%d", st.zoom, vw, vh)
    local fit = math.min(vw / W, vh / H, 1)
    local scale = fit * st.zoom
    local cw = math.min(W, math.max(1, math.floor(vw / scale + 0.5)))
    local ch = math.min(H, math.max(1, math.floor(vh / scale + 0.5)))
    local left = math.floor((W - cw) / 2 + 0.5)
    local top = math.floor((H - ch) / 2 + 0.5)
    if cw < W or ch < H or left > 0 or top > 0 then
      steps[#steps + 1] = { op = "crop", args = { left, top, cw, ch } }
    end
    if math.abs(scale - 1) > 1e-4 then
      steps[#steps + 1] = { op = "resize", args = { string.format("%.6f", scale) } }
    end
  end
  return key, steps
end

local function start_view(st, key, steps)
  cancel_pending(st)
  st.gen = (st.gen or 0) + 1
  local gen = st.gen
  st.pending_key = key
  st.error = nil

  if #steps == 0 then
    st.shown = st.base
    st.shown_key = key
    st.failed_key = nil
    st.pending_key = nil
    return
  end

  local index = 0
  local function run(data)
    if st.gen ~= gen then
      return
    end
    index = index + 1
    local step = steps[index]
    if not step then
      st.shown = data
      st.shown_key = key
      st.failed_key = nil
      st.pending_key = nil
      st.handle = nil
      redraw_panel(st)
      return
    end
    local argv = { step.op, "stdin", ".png" }
    for _, arg in ipairs(step.args) do
      argv[#argv + 1] = tostring(arg)
    end
    local handle = sys.exec_async("vips", argv, {
      stdin = data,
      timeout_ms = TIMEOUT_MS,
      max_output_bytes = MAX_BYTES,
    }, function(result)
      if st.gen ~= gen or result.cancelled then
        return
      end
      if result.exit_code == 0 and #result.stdout > 0 then
        run(result.stdout)
      else
        st.handle = nil
        st.pending_key = nil
        st.failed_key = key
        st.shown_key = nil
        st.error = basename(st.path) .. ": " .. error_text("vips", result)
        redraw_panel(st)
      end
    end)
    if st.gen == gen then
      st.handle = handle
    else
      handle:cancel()
    end
  end
  run(st.base)
end

local function ensure_view(st)
  if not st.base then
    return
  end
  local key, steps = build_plan(st)
  if st.shown_key == key or st.pending_key == key or st.failed_key == key then
    return
  end
  start_view(st, key, steps)
end

local function load_base(st)
  sys.exec_async("vipsthumbnail", {
    "--size", BASE_MAX .. "x" .. BASE_MAX .. ">",
    "--output", ".png",
    st.path,
  }, { timeout_ms = TIMEOUT_MS, max_output_bytes = MAX_BYTES }, function(result)
    if result.cancelled then
      return
    end
    if result.exit_code == 0 and #result.stdout > 0 then
      local w, h = png_dimensions(result.stdout)
      if w and h then
        st.base = result.stdout
        st.width, st.height = w, h
      else
        st.error = basename(st.path) .. ": vipsthumbnail returned invalid PNG"
      end
    else
      st.error = basename(st.path) .. ": " .. error_text("vipsthumbnail", result)
    end
    redraw_panel(st)
  end)
end

local function load_info(st)
  st.info_gen = (st.info_gen or 0) + 1
  local gen = st.info_gen
  Info.fetch(st.path, function(info, err)
    if st.info_gen ~= gen then
      return
    end
    if info then
      st.info = info
      st.info_error = nil
    else
      st.info_error = err
    end
    redraw_panel(st)
  end)
end

local function reset_image(st)
  cancel_pending(st)
  cancel_preview(st)
  st.gen = (st.gen or 0) + 1
  st.preview_gen = (st.preview_gen or 0) + 1
  st.preview_key = nil
  st.preview_pending_key = nil
  st.preview_failed = nil
  st.preview_lines = nil
  st.preview_rows = nil
  st.preview_error = nil
  st.base = nil
  st.width, st.height = nil, nil
  st.shown = nil
  st.shown_key = nil
  st.pending_key = nil
  st.failed_key = nil
  st.error = nil
  st.info = nil
  st.info_error = nil
  st.rot, st.mirror, st.zoom = 0, false, 1
  redraw_panel(st)
  load_base(st)
  load_info(st)
end

local function export_png(st, callback)
  if not st.base then
    callback(nil, "image is still loading")
    return
  end
  local steps = {}
  if st.rot ~= 0 then
    steps[#steps + 1] = { op = "rot", args = { "d" .. (st.rot * 90) } }
  end
  if st.mirror then
    steps[#steps + 1] = { op = "flip", args = { "horizontal" } }
  end

  local index = 0
  local function run(data)
    index = index + 1
    local step = steps[index]
    if not step then
      callback(data, nil)
      return
    end
    local argv = { step.op, "stdin", ".png" }
    for _, arg in ipairs(step.args) do
      argv[#argv + 1] = tostring(arg)
    end
    sys.exec_async("vips", argv, {
      stdin = data,
      timeout_ms = TIMEOUT_MS,
      max_output_bytes = MAX_BYTES,
    }, function(result)
      if result.cancelled then
        return
      end
      if result.exit_code == 0 and #result.stdout > 0 then
        run(result.stdout)
      else
        callback(nil, basename(st.path) .. ": " .. error_text("vips", result))
      end
    end)
  end
  run(st.base)
end

local function copy_image(st)
  export_png(st, function(png, err)
    if not png then
      ttt.notify("Copy failed: " .. tostring(err), "error")
      return
    end
    Clipboard.copy_png(png, function(ok, cerr)
      if ok then
        ttt.notify("Image copied to clipboard")
      else
        ttt.notify("Copy failed: " .. tostring(cerr), "error")
      end
    end)
  end)
end

local function paste_image(st)
  if st.pasting then
    return
  end
  st.pasting = true
  Clipboard.paste(function(bytes, err)
    st.pasting = false
    if not bytes then
      ttt.notify(tostring(err or "Clipboard has no image"), "error")
      return
    end
    local name = basename(st.path)
    ttt.confirm("Replace " .. name .. " with clipboard image converted to " .. st.format .. "?", function()
      if st.pasting then
        return
      end
      st.pasting = true
      Clipboard.write_as(bytes, st.path, st.format:lower(), function(ok, werr)
        st.pasting = false
        if not ok then
          ttt.notify("Paste failed: " .. tostring(werr), "error")
          return
        end
        ttt.notify("Pasted clipboard image into " .. name .. " (" .. st.format .. ")")
        reset_image(st)
      end)
    end)
  end)
end

local function open_metadata(st)
  Metadata.open(st.path, {
    on_change = function()
      redraw_panel(st)
    end,
  })
end

local function apply(st)
  if st.base then
    st.failed_key = nil
    st.preview_failed = nil
    redraw_panel(st)
  end
end

local function rotate_cw(st)
  if st.mirror then
    st.rot = (st.rot + 3) % 4
  else
    st.rot = (st.rot + 1) % 4
  end
  apply(st)
end

local function rotate_ccw(st)
  if st.mirror then
    st.rot = (st.rot + 1) % 4
  else
    st.rot = (st.rot + 3) % 4
  end
  apply(st)
end

local function flip_h(st)
  st.mirror = not st.mirror
  apply(st)
end

local function flip_v(st)
  st.mirror = not st.mirror
  st.rot = (st.rot + 2) % 4
  apply(st)
end

local function set_zoom(st, zoom)
  zoom = math.max(MIN_ZOOM, math.min(MAX_ZOOM, zoom))
  if math.abs(zoom - st.zoom) < 1e-4 then
    return
  end
  st.zoom = zoom
  apply(st)
end

local function zoom_in(st)
  set_zoom(st, st.zoom * ZOOM_STEP)
end

local function zoom_out(st)
  set_zoom(st, st.zoom / ZOOM_STEP)
end

local function reset_view(st)
  st.rot, st.mirror, st.zoom = 0, false, 1
  apply(st)
end

local function on_event(st, ev)
  if ev.type == "mouse" then
    if ev.button == "wheel_up" then
      zoom_in(st)
    elseif ev.button == "wheel_down" then
      zoom_out(st)
    end
    return
  end
  if ev.type ~= "key" then
    return
  end
  if ev.mod ~= nil and ev.mod ~= "" and ev.mod ~= "shift" then
    return
  end

  local key = ev.key
  local lower = key:lower()
  if lower == "r" then
    if key == "R" or ev.mod == "shift" then
      rotate_ccw(st)
    else
      rotate_cw(st)
    end
  elseif lower == "h" then
    flip_h(st)
  elseif lower == "v" then
    flip_v(st)
  elseif key == "+" or key == "=" then
    zoom_in(st)
  elseif key == "-" or key == "_" then
    zoom_out(st)
  elseif key == "0" then
    reset_view(st)
  elseif lower == "m" then
    open_metadata(st)
  elseif lower == "c" then
    copy_image(st)
  elseif lower == "p" then
    paste_image(st)
  end
end

local function render_toolbar(st, panel)
  panel:hstack({
    height = 1,
    render = function(row)
      row:button({ label = "⟲", on_click = function() rotate_ccw(st) end })
      row:button({ label = "⟳", on_click = function() rotate_cw(st) end })
      row:button({ label = "⇆", on_click = function() flip_h(st) end })
      row:button({ label = "⇅", on_click = function() flip_v(st) end })
      row:button({ label = "-", on_click = function() zoom_out(st) end })
      row:button({ label = "+", on_click = function() zoom_in(st) end })
      row:button({ label = "Reset", on_click = function() reset_view(st) end })
      row:button({ label = "Meta", on_click = function() open_metadata(st) end })
      row:button({ label = "Copy", on_click = function() copy_image(st) end })
      row:button({ label = "Paste", on_click = function() paste_image(st) end })
      row:label({ text = status_text(st), style = "muted" })
    end,
  })
end

local function open_image(path, tab)
  local st = {
    path = path,
    tab = tab,
    format = ((path:match("%.([^./\\]+)$") or "img"):upper()),
    rot = 0,
    mirror = false,
    zoom = 1,
    gen = 0,
    cols = 0,
    rows = 0,
  }

  tab.on_event = function(ev)
    on_event(st, ev)
  end

  tab.render = function(panel)
    tab.panel = panel
    local cols, rows = panel:size()
    st.cols, st.rows = cols, rows
    if st.base or st.error then
      render_toolbar(st, panel)
    end
    if st.error then
      panel:label({ text = st.error, style = "danger" })
      return
    end
    if not st.base then
      panel:label({ text = "Loading " .. basename(path) .. "...", style = "muted" })
      return
    end
    if not graphics_available() then
      ensure_preview(st, cols, rows)
      if cols > 0 and rows > 1 then
        panel:clear(0, 1, cols, rows - 1)
      end
      if st.preview_error then
        panel:text(0, 1, st.preview_error, "danger")
      elseif st.preview_rows then
        for cy, row in ipairs(st.preview_rows) do
          if cy > rows - 1 then
            break
          end
          for x = 1, cols do
            local cell = row[x]
            if cell then
              panel:cell(x - 1, cy, cell.ch, cell.style)
            end
          end
        end
      else
        panel:text(0, 1, "Rendering text preview...", "muted")
      end
      return
    end
    ensure_view(st)
    if st.shown then
      panel:image({ data = st.shown, fit = "contain", alt = basename(path) })
    else
      panel:label({ text = "Loading " .. basename(path) .. "...", style = "muted" })
    end
  end

  load_base(st)
  load_info(st)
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
