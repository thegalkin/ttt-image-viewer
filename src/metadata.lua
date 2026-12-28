local ttt = require("ttt")
local json = require("ttt.json")
local sys = require("ttt.system")

local COMMON_FIELDS = {
  { tag = "Title", label = "Title" },
  { tag = "Description", label = "Description" },
  { tag = "Artist", label = "Artist" },
  { tag = "Copyright", label = "Copyright" },
  { tag = "Software", label = "Software" },
  { tag = "Comment", label = "Comment" },
  { tag = "DateTimeOriginal", label = "DateTimeOriginal" },
}

local INSTALL_LINES = {
  "ExifTool not found in PATH.",
  "Install it:",
  "  macOS:   brew install exiftool",
  "  Debian:  sudo apt install libimage-exiftool-perl",
  "  Arch:    sudo pacman -S perl-image-exiftool",
  "  Windows: winget install exiftool",
}

local M = {}

local function basename(path)
  return path:match("([^/\\]+)$") or path
end

local function compact_text(s)
  local text = tostring(s or ""):gsub("%s+", " ")
  text = text:gsub("^%s+", ""):gsub("%s+$", "")
  if #text > 240 then
    text = text:sub(1, 237) .. "..."
  end
  return text
end

local function format_value(value)
  if type(value) == "table" then
    local parts = {}
    for _, item in ipairs(value) do
      parts[#parts + 1] = format_value(item)
    end
    if #parts == 0 then
      for _, item in pairs(value) do
        parts[#parts + 1] = format_value(item)
      end
    end
    return table.concat(parts, ", ")
  end
  if value == nil then
    return ""
  end
  return tostring(value)
end

local function is_noise(key)
  return key == "SourceFile"
    or key:sub(1, 7) == "System:"
    or key:match(":ExifToolVersion$") ~= nil
    or key == "ExifTool:ExifToolVersion"
end

local function valid_tag(tag)
  return tag:match("^[%a_][%w_%-%.:]*$") ~= nil
end

local function missing_exiftool(result)
  if result.exit_code ~= -1 then
    return false
  end
  local text = string.lower((result.stderr or "") .. " " .. (result.stdout or ""))
  if text:find("timed out", 1, true) or text:find("cancelled", 1, true) then
    return false
  end
  return true
end

local function error_detail(result)
  local text = compact_text((result.stdout or "") .. " " .. (result.stderr or ""))
  if text == "" then
    text = "exiftool exited with code " .. tostring(result.exit_code)
  end
  return text
end

local function write_failure(result)
  local text = compact_text((result.stdout or "") .. " " .. (result.stderr or ""))
  if result.exit_code == 0 and text:find("1 image files updated", 1, true) then
    return nil
  end
  if text == "" then
    text = "exiftool exited with code " .. tostring(result.exit_code)
  end
  return text
end

local function refresh(st)
  if not st.closed and st.panel then
    st.panel:redraw()
  end
end

local function find_field_value(rows, tag)
  local wanted = string.lower(tag)
  for _, row in ipairs(rows) do
    local short = row.key:match("([^:]+)$") or row.key
    if string.lower(short) == wanted and row.value ~= "" then
      return row.value
    end
  end
  return ""
end

local function load_metadata(st)
  if st.closed then
    return
  end
  st.loading = true
  st.error = nil
  st.missing = false
  st.load_seq = st.load_seq + 1
  local seq = st.load_seq
  refresh(st)

  sys.exec_async("exiftool", { "-json", "-G1", "-s", "-a", st.path }, st.opts, function(result)
    if st.closed or seq ~= st.load_seq then
      return
    end
    st.loading = false
    if missing_exiftool(result) then
      st.rows = {}
      st.missing = true
      st.error = "ExifTool is not installed."
      ttt.notify("ExifTool not found in PATH", "error")
      refresh(st)
      return
    end
    if result.exit_code ~= 0 then
      st.rows = {}
      st.error = "Could not read metadata: " .. error_detail(result)
      refresh(st)
      return
    end
    local data, decode_err = json.decode(result.stdout or "")
    if type(data) ~= "table" or type(data[1]) ~= "table" then
      st.rows = {}
      st.error = "Could not parse metadata: " .. tostring(decode_err or "unexpected output")
      refresh(st)
      return
    end
    local meta = data[1]
    local keys = {}
    for key in pairs(meta) do
      keys[#keys + 1] = key
    end
    table.sort(keys)
    local rows = {}
    for _, key in ipairs(keys) do
      if not is_noise(key) then
        rows[#rows + 1] = { key = key, value = format_value(meta[key]) }
      end
    end
    st.rows = rows
    refresh(st)
  end)
end

local function begin_edit(st)
  local fields = {}
  for _, field in ipairs(COMMON_FIELDS) do
    fields[field.tag] = find_field_value(st.rows, field.tag)
  end
  st.fields = fields
  st.custom_tag = ""
  st.custom_value = ""
  st.form_error = nil
  st.feedback = nil
  st.mode = "edit"
  refresh(st)
end

local function cancel_edit(st)
  st.mode = "view"
  st.form_error = nil
  st.feedback = nil
  refresh(st)
end

local function close_dialog(st)
  st.closed = true
  st.panel = nil
  ttt.close_dialog()
end

local function finish_write(st, result, ok_message)
  local failure = write_failure(result)
  if failure then
    st.busy = false
    st.feedback = "Write failed: " .. failure
    st.feedback_style = "danger"
    ttt.notify("Metadata write failed: " .. failure, "error")
    refresh(st)
    return
  end

  st.busy = false
  st.mode = "view"
  st.feedback = ok_message
  st.feedback_style = "success"
  ttt.notify(ok_message, "info")
  if not st.closed then
    load_metadata(st)
  end
  if type(st.opts.on_change) == "function" then
    local ok, err = pcall(st.opts.on_change)
    if not ok then
      ttt.log("error", "metadata on_change: " .. tostring(err))
    end
  end
end

local function build_edit_args(st)
  local args = { "-overwrite_original" }
  for _, field in ipairs(COMMON_FIELDS) do
    args[#args + 1] = "-" .. field.tag .. "=" .. tostring(st.fields[field.tag] or "")
  end
  local tag = st.custom_tag or ""
  if tag ~= "" then
    args[#args + 1] = "-" .. tag .. "=" .. tostring(st.custom_value or "")
  end
  args[#args + 1] = st.path
  return args
end

local function save_edit(st)
  if st.busy then
    return
  end
  local tag = st.custom_tag or ""
  if tag ~= "" and not valid_tag(tag) then
    st.form_error = "Invalid custom tag: use letters, digits, _ - . : only, no spaces or '='"
    ttt.notify("Invalid metadata tag name", "error")
    refresh(st)
    return
  end
  st.form_error = nil
  st.busy = true
  st.feedback = nil
  refresh(st)
  sys.exec_async("exiftool", build_edit_args(st), st.opts, function(result)
    finish_write(st, result, "Metadata saved")
  end)
end

local function clear_metadata(st)
  if st.busy then
    return
  end
  ttt.confirm("Remove all metadata from " .. st.name .. "?", function()
    if st.busy then
      return
    end
    st.busy = true
    st.mode = "view"
    st.feedback = nil
    refresh(st)
    sys.exec_async("exiftool", { "-overwrite_original", "-all=", st.path }, st.opts, function(result)
      finish_write(st, result, "Metadata cleared")
    end)
  end)
end

local function render_view_content(sp, st)
  if st.loading then
    sp:label({ text = "Loading metadata...", style = "muted" })
    return
  end
  if st.error then
    sp:label({ text = st.error, style = "danger" })
    if st.missing then
      for _, line in ipairs(INSTALL_LINES) do
        sp:label({ text = line, style = "muted" })
      end
    end
    return
  end
  if #st.rows == 0 then
    sp:label({ text = "No metadata found.", style = "muted" })
    return
  end
  for _, row in ipairs(st.rows) do
    sp:label({ text = row.key .. ": " .. row.value })
  end
end

local function render_edit_content(sp, st)
  sp:label({ text = "Empty field removes that tag.", style = "muted" })
  for _, field in ipairs(COMMON_FIELDS) do
    sp:label({ text = field.label, style = "muted" })
    sp:input({
      value = st.fields[field.tag] or "",
      placeholder = field.label,
      on_change = function(text)
        st.fields[field.tag] = text
      end,
    })
  end
  sp:label({ text = "Custom tag (optional)", style = "muted" })
  sp:input({
    value = st.custom_tag or "",
    placeholder = "e.g. XMP:Subject",
    on_change = function(text)
      st.custom_tag = text
    end,
  })
  sp:input({
    value = st.custom_value or "",
    placeholder = "Custom value",
    on_change = function(text)
      st.custom_value = text
    end,
  })
  if st.form_error then
    sp:label({ text = st.form_error, style = "danger" })
  end
end

local function render_dialog(st)
  return function(panel)
    st.panel = panel
    panel:vstack({
      gap = 0,
      render = function(p)
        p:scrollview({
          key_scroll = st.mode == "view",
          render = function(sp)
            if st.mode == "edit" then
              render_edit_content(sp, st)
            else
              render_view_content(sp, st)
            end
          end,
        })
        if st.feedback then
          p:label({ text = st.feedback, style = st.feedback_style or "muted" })
        end
        p:hstack({
          gap = 1,
          align = "right",
          render = function(bp)
            if st.mode == "edit" then
              bp:button({
                label = "Save",
                style = "inverse",
                disabled = st.busy,
                on_click = function()
                  save_edit(st)
                end,
              })
              bp:button({
                label = "Cancel",
                style = "muted",
                disabled = st.busy,
                on_click = function()
                  cancel_edit(st)
                end,
              })
            else
              local unavailable = st.busy or st.loading or st.error ~= nil
              bp:button({
                label = "Edit",
                disabled = unavailable,
                on_click = function()
                  begin_edit(st)
                end,
              })
              bp:button({
                label = "Clear",
                disabled = unavailable,
                on_click = function()
                  clear_metadata(st)
                end,
              })
              bp:button({
                label = "Close",
                style = "muted",
                on_click = function()
                  close_dialog(st)
                end,
              })
            end
          end,
        })
      end,
    })
  end
end

function M.open(path, opts)
  if type(path) ~= "string" or path == "" then
    ttt.notify("Metadata: no file path given", "error")
    return false
  end
  if type(opts) ~= "table" then
    opts = {}
  end

  local st = {
    path = path,
    name = basename(path),
    opts = opts,
    mode = "view",
    loading = true,
    missing = false,
    error = nil,
    rows = {},
    fields = {},
    custom_tag = "",
    custom_value = "",
    form_error = nil,
    feedback = nil,
    feedback_style = nil,
    busy = false,
    load_seq = 0,
    panel = nil,
    closed = false,
  }

  local shown = ttt.open_dialog({
    title = "Metadata — " .. st.name,
    width = 86,
    height = 22,
    render = render_dialog(st),
    on_close = function()
      st.closed = true
      st.panel = nil
    end,
  })
  if not shown then
    ttt.notify("Could not open metadata dialog", "error")
    return false
  end

  load_metadata(st)
  return true
end

return M
