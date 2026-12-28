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
  local parts = { IMAGE_GLYPH .. " " .. st.format, tostring(math.floor(st.zoom * 100 + 0.5)) .. "%" }
  if st.rot ~= 0 then
    parts[#parts + 1] = "rot " .. (st.rot * 90) .. "°"
  end
  if st.mirror then
    parts[#parts + 1] = "mirror"
  end
  return table.concat(parts, "  ")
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

local function apply(st)
  if st.base then
    st.failed_key = nil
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
    ensure_view(st)
    if st.shown then
      panel:image({ data = st.shown, fit = "contain", alt = basename(path) })
    else
      panel:label({ text = "Loading " .. basename(path) .. "...", style = "muted" })
    end
  end

  load_base(st)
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
