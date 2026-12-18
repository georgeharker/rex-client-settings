-- rex_client_settings: save Rex.app settings to a JSON file and restore them.
--
-- Rex has no API to read client settings yet, so `save` copies the app's stored
-- preferences (`defaults export` + `plutil`) to JSON, as stored: same keys,
-- same values, machine state left out, data blobs that hold JSON decoded.
--
-- `restore` only performs the app's own setting actions (client.perform), never
-- `defaults write`. MAP below says which action sets each stored key; keys with
-- no action stay in the file as a record and are reported as not restored.
-- When Rex adds a settings read API, replace read_prefs() with it.
--
-- Actions:
--   client_settings_save                       write the JSON file
--   client_settings_restore  [dry_run=true]    perform the saved settings
--
-- opts.file       JSON path (default: ~/.config/rex/client-settings.json; writes follow symlinks)
-- opts.domain     preferences domain (default: com.superlogical.rex)
-- opts.shortcuts  what to do with shortcuts changed in the app's Settings window, which the app
--                 keeps in its own file (Shortcuts/shortcuts.json), not in its preferences, and
--                 which no API can set:
--                   "file" (default)  save copies the file into the JSON; restore writes it
--                                     back (restart Rex to load it)
--                   "lua"             save merges them into a Lua file of rex.unbind/rex.bind
--                                     lines that your init.lua requires; restore does nothing
--                   false             ignore them
-- opts.shortcuts_file  the app's shortcuts file
--                 (default: ~/Library/Application Support/<domain>/Shortcuts/shortcuts.json)
-- opts.shortcuts_lua   the generated Lua file, for shortcuts = "lua"
--                 (default: ~/.config/rex/shortcuts.lua, beside init.lua; writes follow symlinks)
-- opts.backup     with shortcuts = "file", keep the replaced file as shortcuts.json.bak
--                 (default true)

local M = {}

local P = "client.setting."
local W = "Workspace."

-- Machine state, never saved.
local SKIP = {
  ["RexSync.servers"] = true,
  ["Workspace.lastFocusedSession"] = true,
  ["Workspace.programActivitySeen"] = true,
  ["Workspace.launchKeyboardLayoutID"] = true,
  ["Workspace.openWindows"] = true,
  ["Workspace.sessionOrder"] = true,
  ["Workspace.sidebarWidth"] = true,
  ["Workspace.mutedTabs"] = true,
  ["Workspace.unreadMarks"] = true,
  ["rex.local-server.cached-route.v1"] = true,
  ["rex.sync.hosts-migrated.v1"] = true,
  ["rex.server.hosted-web-client-origin-removed"] = true,
  ["rex.server.run-mode"] = true,      -- how this machine's server is installed
  ["rex.server.tailnet-enabled"] = true, -- per-machine network identity
}
local SKIP_PREFIX = { "NS", "Apple", "SU", "Onboarding.", "Shortcuts.", "com.apple." }

---@class ClientSettingMapping
---@field action string   the action that sets this key
---@field kind "bool"|"number"|"string"|"enum"
---@field arg? string     argument name (default "value")
---@field scale? number   action value = stored value * scale (stored 0.7 -> 70)
---@field raw? table<string, string>  enum choice -> stored value, where not camelCase

-- Stored key -> setting action. Enum values are stored camelCase
-- (active_panes -> activePanes) unless `raw` says otherwise.
--
-- Coverage: MAP names every setting action a stored key could mean, but a key
-- is only stored once you change it from its default, so untouched keys have
-- never round-tripped. `check = true` on save verifies the whole map against
-- live action metadata (see check_map): action exists, arg exists with the
-- expected type, and every enum value in `raw` and in the stored prefs is a
-- real enum choice. What checking cannot prove: a never-toggled key whose
-- stored name isn't the action name camelCased (fails loudly at restore, the
-- action rejects invalid values), and number ranges (no metadata; only the
-- opacity scale=100 is confirmed empirically).
---@type table<string, ClientSettingMapping>
local MAP = {
  [W .. "notificationPosition"]               = { action = P .. "notifications.overview.position", kind = "enum" },
  [W .. "showsProgramStatusInTabs"]           = { action = P .. "notifications.activity.tab_activity", kind = "bool" },
  [W .. "showsIdleProgramsInActivity"]        = { action = P .. "notifications.activity.idle_in_activity", kind = "bool" },
  [W .. "showsProgramActivityNotifications"]  = { action = P .. "notifications.activity.system_notifications", kind = "bool" },
  [W .. "showsProgramActivityDockBadge"]      = { action = P .. "notifications.activity.dock_badge", kind = "bool" },
  [W .. "playsProgramActivitySounds"]         = { action = P .. "notifications.activity.sounds", kind = "bool" },
  [W .. "programActivitySoundVolume"]         = { action = P .. "notifications.activity.sound_volume", kind = "number" },
  [W .. "allowsTerminalNotifications"]        = { action = P .. "notifications.macos.terminal_notifications", kind = "bool" },
  [W .. "appearance"]                         = { action = P .. "interface.appearance.scheme", kind = "enum" },
  [W .. "interfaceStyle"]                     = { action = P .. "interface.appearance.style", kind = "enum" },
  [W .. "toolbarBehavior"]                    = { action = P .. "interface.toolbar.auto_hide_toolbar", kind = "enum" },
  [W .. "tabsFillAvailableSpace"]             = { action = P .. "interface.tab_behavior.fill", kind = "bool" },
  [W .. "lastTabCloseBehavior"]               = { action = P .. "interface.tab_closing.last_tab", kind = "enum" },
  [W .. "tabIconColorMode"]                   = { action = P .. "interface.tabs.color", kind = "enum" },
  [W .. "shellIconTheme"]                     = { action = P .. "interface.tabs.shell_icon_theme", kind = "enum", raw = { theme = "themed" } },
  [W .. "tabIconCount"]                       = { action = P .. "interface.tabs.count", kind = "number" },
  [W .. "paneDensity"]                        = { action = P .. "interface.panes.density", kind = "enum" },
  [W .. "paneHeaderVisibility"]               = { action = P .. "interface.panes.headers", kind = "enum" },
  [W .. "sidebarTextPointSize"]               = { action = P .. "interface.window.sidebar_text_size", kind = "number" },
  [W .. "preservesWindowWidthOnSidebarToggle"] = { action = P .. "interface.window.window_width", kind = "bool" },
  [W .. "sidebarSwipe"]                       = { action = P .. "interface.window.sidebar_swipe", kind = "enum" },
  [W .. "terminalPaddingX"]                   = { action = P .. "interface.pane_padding.horizontal", kind = "number" },
  [W .. "terminalPaddingY"]                   = { action = P .. "interface.pane_padding.vertical", kind = "number" },
  [W .. "terminalPaddingColor"]               = { action = P .. "interface.pane_padding.color", kind = "enum" },
  [W .. "tintsPanesWithProgramBackground"]    = { action = P .. "interface.pane_padding.program_background", kind = "bool" },
  [W .. "showsActivePaneBorder"]              = { action = P .. "interface.active_panes.active_border", kind = "bool" },
  [W .. "activePaneBorderColor"]              = { action = P .. "interface.active_panes.active_border_color", kind = "enum" },
  [W .. "activePaneBorderOpacity"]            = { action = P .. "interface.active_panes.active_border_opacity", kind = "number", scale = 100 },
  [W .. "activePaneBorderTransition"]         = { action = P .. "interface.active_panes.active_border_animation", kind = "enum" },
  [W .. "inactivePaneContentOpacity"]         = { action = P .. "interface.inactive_panes.content_opacity", kind = "number", scale = 100 },
  [W .. "inactivePaneSurfaceOpacity"]         = { action = P .. "interface.inactive_panes.surface_opacity", kind = "number", scale = 100 },
  [W .. "balancesSplitsOnCreation"]           = { action = P .. "interface.splits_focus.autobalance", kind = "bool" },
  [W .. "focusFollowsMouse"]                  = { action = P .. "interface.splits_focus.focus_follows_mouse", kind = "bool" },
  [W .. "usesGestures"]                       = { action = P .. "interface.keyboard_trackpad.use_gestures", kind = "bool" },
  [W .. "animationStyle"]                     = { action = P .. "interface.animation.style", kind = "enum" },
  [W .. "appIcon"]                           = { action = P .. "interface.app_icon.selection", kind = "enum",
                                                  raw = { twilight = "dark" } }, -- older builds stored "dark"
  [W .. "appIconVisibility"]                  = { action = P .. "interface.app_icon.show_app_icon", kind = "enum" },
  [W .. "showsWindowOnLaunch"]                = { action = P .. "interface.launch.show_window", kind = "bool" },
  [W .. "lightThemeID"]                       = { action = P .. "themes.light.palette", kind = "string" },
  [W .. "lightUsesExtendedThemePalette"]      = { action = P .. "themes.light.extended_palette", kind = "bool" },
  [W .. "darkThemeID"]                        = { action = P .. "themes.dark.palette", kind = "string" },
  [W .. "darkUsesExtendedThemePalette"]       = { action = P .. "themes.dark.extended_palette", kind = "bool" },
  [W .. "terminalFontName"]                   = { action = P .. "terminal.typography.font", kind = "string" },
  [W .. "terminalFontPointSize"]              = { action = P .. "terminal.typography.size", kind = "number" },
  [W .. "terminalFontStyle"]                  = { action = P .. "terminal.typography.style", kind = "string" },
  [W .. "terminalAllowsLigatures"]            = { action = P .. "terminal.advanced_fonts.ligatures", kind = "bool" },
  [W .. "terminalSynthesizesMissingStyles"]   = { action = P .. "terminal.advanced_fonts.synthesize", kind = "bool" },
  [W .. "terminalFontSmoothing"]              = { action = P .. "terminal.advanced_fonts.smoothing", kind = "bool" },
  [W .. "terminalImproveTextContrast"]        = { action = P .. "terminal.colors.contrast", kind = "bool" },
  [W .. "terminalUseThemePalette"]            = { action = P .. "terminal.colors.palette", kind = "bool" },
  [W .. "terminalCursorBlinkIntervalMilliseconds"] = { action = P .. "terminal.cursor.interval", kind = "number" },
  [W .. "terminalCursorStyle"]                = { action = P .. "terminal.cursor.style", kind = "enum" },
  [W .. "terminalCursorStyleForced"]          = { action = P .. "terminal.cursor.force", kind = "bool" },
  [W .. "cursorShadersEnabled"]               = { action = P .. "terminal.cursor.shaders", kind = "bool" },
  [W .. "cursorShader"]                       = { action = P .. "terminal.cursor.shader", kind = "enum" },
  [W .. "showsKeySequenceHints"]              = { action = P .. "terminal.keyboard.sequence_hints", kind = "bool" },
  [W .. "terminalOptionKeyBehavior"]          = { action = P .. "terminal.keyboard.option", kind = "enum" },
  [W .. "terminalSmoothScrolling"]            = { action = P .. "terminal.scrolling.smooth", kind = "bool" },
  [W .. "terminalCopyOnSelect"]               = { action = P .. "terminal.selection.copy_on_select", kind = "bool" },
  [W .. "terminalCopyAnimation"]              = { action = P .. "terminal.selection.play_animation_on_copy", kind = "bool" },
  [W .. "terminalSelectionForeground"]        = { action = P .. "terminal.selection.foreground", kind = "enum" },
  [W .. "terminalSelectionBackground"]        = { action = P .. "terminal.selection.background", kind = "enum" },
  [W .. "terminalSelectionRoundedCorners"]    = { action = P .. "terminal.selection.corners", kind = "bool" },
  [W .. "terminalCustomSchemeLinks"]          = { action = P .. "terminal.links.custom_schemes", kind = "enum" },
  [W .. "insertPathShowsRecentPaths"]         = { action = P .. "terminal.path_browser.recent_paths", kind = "bool" },
  [W .. "prefersGeneratedTitles"]             = { action = P .. "terminal.titles.prefer_generated", kind = "bool" },
  [W .. "terminalStartupCommand"]             = { action = P .. "terminal.shell.command", kind = "string" },
  [W .. "sshAgentChoice"]                     = { action = P .. "remote_hosts.ssh.agent", kind = "enum" },
  [W .. "sshAgentCustomPath"]                 = { action = P .. "remote_hosts.ssh.custom_path", kind = "string" },
  ["rex.developer-mode-enabled"]              = { action = P .. "developer.mode.enabled", kind = "bool" },
  [W .. "experiments.terminalGridAnchor"]     = { action = P .. "developer.experimental.terminal_anchor", kind = "enum" },
  [W .. "experiments.usesNewQuickSwitcher"]   = { action = P .. "developer.experimental.new_quick_switcher", kind = "bool" },
  ["RexAppUpdateChannel"]                     = { action = "client.update.set_channel", kind = "enum", arg = "channel" },
}

-- Per-status activity preferences: one JSON blob, one action per status.
local STATUS_KEY = W .. "programActivityStatusPreferences"
local STATUS_FIELDS = {
  isEnabled = "value", showsInTabs = "tabs", showsNotification = "notifications",
  badgesDockIcon = "dock_badge", playsSound = "sound", sound = "sound_name",
}

local config = { domain = "com.superlogical.rex", shortcuts = "file", backup = true }

---------------------------------------------------------------------------

---@param key string
local function skipped(key)
  if SKIP[key] then return true end
  for _, p in ipairs(SKIP_PREFIX) do
    if key:sub(1, #p) == p then return true end
  end
  return false
end

---@param argv string[]
---@param opts? RexExecOptions
---@return string
local function sh(argv, opts)
  local r, err = rex.exec(argv, opts)
  if not r then error(argv[1] .. ": " .. tostring(err), 0) end
  if not r.ok then error(table.concat(argv, " ") .. ": " .. r.stderr, 0) end
  return r.stdout
end

-- plutil key paths split on dots, so escape the dots inside a key.
---@param key string
local function esc(key) return (key:gsub("%.", "\\.")) end

---@return string
local function settings_path()
  if config.file then return config.file end
  local cfg = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/rex"
  return cfg .. "/client-settings.json"
end

---@return string
local function shortcuts_path()
  if config.shortcuts_file then return config.shortcuts_file end
  return os.getenv("HOME") .. "/Library/Application Support/" .. config.domain .. "/Shortcuts/shortcuts.json"
end

---@param path string
---@return string?
local function read_file(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

-- The saved settings file, decoded.
---@return table
local function read_doc()
  local path = settings_path()
  local s = read_file(path)
  if not s then error("can't read " .. path, 0) end
  local doc = rex.json.decode(s)
  if type(doc) ~= "table" or type(doc.prefs) ~= "table" then error(path .. " has no prefs", 0) end
  return doc
end

-- A binding's keys as the config file writes them: a sequence joined with >,
-- prefixed with its mode and a slash.
---@param b { keys?: string[], mode?: string }
---@return string?
local function key_string(b)
  if type(b.keys) ~= "table" or #b.keys == 0 then return nil end
  local k = table.concat(b.keys, ">")
  if b.mode then k = b.mode .. "/" .. k end
  return k
end

---------------------------------------------------------------------------
-- shortcuts = "lua": a generated file of rex.unbind / rex.bind lines.
--
-- One entry per line: { op = "bind"|"unbind", key = string|{ mode = name }, action?, args? }.
-- Saving reads the existing file back by running it with a recording `rex`, so hand edits
-- (removed lines, changed args) are kept; comments and other code are not.

---@return string
local function shortcuts_lua_path()
  if config.shortcuts_lua then return config.shortcuts_lua end
  local cfg = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/rex"
  return cfg .. "/shortcuts.lua"
end

-- The entries an existing generated file makes, in order. Config Lua's load() takes only a
-- reader function and ignores an env table, so the file runs as the body of a function whose
-- `rex` parameter is the recorder. The wrapper adds no line, so errors point at the right line.
---@param path string
---@return table[]
local function read_shortcuts_lua(path)
  local src = read_file(path)
  if not src then return {} end
  local entries = {}
  local recorder = {
    bind = function(key, action, args)
      entries[#entries + 1] = { op = "bind", key = key, action = action, args = args }
    end,
    unbind = function(key, action)
      entries[#entries + 1] = { op = "unbind", key = key, action = action }
    end,
  }
  local chunk, sent = "return function(rex) " .. src .. "\nend", false
  local fn, err = load(function()
    if sent then return nil end
    sent = true
    return chunk
  end, "=" .. path, "t")
  if not fn then error(err, 0) end
  local ok, e = pcall(function() fn()(recorder) end)
  if not ok then error(path .. ": " .. tostring(e), 0) end
  return entries
end

-- The app's Settings layer as entries: its removals, then its bindings.
---@param layer table
---@return table[]
local function layer_entries(layer)
  local entries = {}
  for _, r in ipairs(layer.removals or {}) do
    local k = key_string(r)
    if k then
      entries[#entries + 1] = { op = "unbind", key = k, action = r.action }
    elseif r.mode and not r.action then
      entries[#entries + 1] = { op = "unbind", key = { mode = r.mode } }
    end
  end
  for _, b in ipairs(layer.bindings or {}) do
    local k = key_string(b)
    if k and b.action then
      entries[#entries + 1] = { op = "bind", key = k, action = b.action, args = b.args }
    end
  end
  return entries
end

---@param e table
---@return string
local function entry_id(e)
  local k = type(e.key) == "table" and ("mode:" .. tostring(e.key.mode)) or tostring(e.key)
  return e.op .. "\0" .. k .. "\0" .. tostring(e.action)
end

-- Existing entries, with each new entry replacing the one with the same op, key and action,
-- or appended. Returns the merged list and how many were new.
---@param old table[]
---@param new table[]
---@return table[], integer
local function merge_entries(old, new)
  local out, at, added = {}, {}, 0
  for _, e in ipairs(old) do
    out[#out + 1] = e
    at[entry_id(e)] = #out
  end
  for _, e in ipairs(new) do
    local i = at[entry_id(e)]
    if i then
      out[i] = e
    else
      out[#out + 1] = e
      at[entry_id(e)] = #out
      added = added + 1
    end
  end
  return out, added
end

-- A Lua literal for a JSON-like value, keys sorted.
---@param v any
---@return string
local function lua_literal(v)
  local t = type(v)
  if t == "string" then return string.format("%q", v) end
  if t == "number" or t == "boolean" then return tostring(v) end
  if t ~= "table" then return "nil" end
  local parts = {}
  if #v > 0 then
    for i = 1, #v do parts[#parts + 1] = lua_literal(v[i]) end
  else
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    for _, k in ipairs(keys) do
      local name = k:match("^[%a_][%w_]*$") and k or ("[" .. string.format("%q", k) .. "]")
      parts[#parts + 1] = name .. " = " .. lua_literal(v[k])
    end
  end
  if #parts == 0 then return "{}" end
  return "{ " .. table.concat(parts, ", ") .. " }"
end

-- The generated file: removals first, then bindings, each group in merged order.
---@param entries table[]
---@return string
local function render_shortcuts_lua(entries)
  local lines = {
    "-- Rex shortcuts, written by rex-client-settings (Client Settings: Save) from the app's",
    "-- Settings window. Saving adds new ones and keeps what is here, so it's safe to clear them",
    "-- in the Settings window afterwards. To drop one, clear it there and delete its line here.",
    "-- Comments are not kept.",
    "",
  }
  for _, op in ipairs({ "unbind", "bind" }) do
    for _, e in ipairs(entries) do
      if e.op == op then
        local k = lua_literal(e.key)
        if op == "unbind" then
          lines[#lines + 1] = e.action and ("rex.unbind(" .. k .. ", " .. lua_literal(e.action) .. ")")
            or ("rex.unbind(" .. k .. ")")
        else
          local a = e.args ~= nil and next(e.args) ~= nil and (", " .. lua_literal(e.args)) or ""
          lines[#lines + 1] = "rex.bind(" .. k .. ", " .. lua_literal(e.action) .. a .. ")"
        end
      end
    end
  end
  return table.concat(lines, "\n") .. "\n"
end

-- Sorted, indented JSON, so the file diffs cleanly.
-- Fields that are always lists, so an empty one is written [] rather than {}
-- (Lua can't tell the two apart). These are the shortcuts file's lists.
local ARRAY_FIELDS = { bindings = true, removals = true, keys = true, migrations = true }

---@param v any
---@param indent? string
---@param field? string  the key v is stored under, if any
---@return string
local function encode(v, indent, field)
  indent = indent or ""
  if type(v) ~= "table" then return rex.json.encode(v) or "null" end
  local inner = indent .. "  "
  local parts = {}
  if #v > 0 then
    for i = 1, #v do parts[#parts + 1] = inner .. encode(v[i], inner) end
    return "[\n" .. table.concat(parts, ",\n") .. "\n" .. indent .. "]"
  end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  if #keys == 0 then return ARRAY_FIELDS[field] and "[]" or "{}" end
  table.sort(keys)
  for _, k in ipairs(keys) do
    parts[#parts + 1] = inner .. encode(tostring(k)) .. ": " .. encode(v[k], inner, tostring(k))
  end
  return "{\n" .. table.concat(parts, ",\n") .. "\n" .. indent .. "}"
end

-- The app's stored preferences, minus machine state. Data values holding JSON
-- are decoded; other data is kept as { base64 = "..." }.
---@return table<string, any>
local function read_prefs()
  local tmp = os.tmpname()
  sh({ "defaults", "export", config.domain, tmp })
  sh({ "plutil", "-convert", "xml1", tmp })
  local f = assert(io.open(tmp, "r"))
  local xml = f:read("*a")
  f:close()

  local prefs, remove = {}, {}
  for key, kind in xml:gmatch("\n\t<key>(.-)</key>\n\t<(%a+)") do
    if skipped(key) then
      remove[#remove + 1] = key
    elseif kind == "data" then
      local b64 = sh({ "plutil", "-extract", esc(key), "raw", "-o", "-", tmp }):gsub("%s+", "")
      prefs[key] = rex.json.decode(sh({ "base64", "-d" }, { stdin = b64 })) or { base64 = b64 }
      remove[#remove + 1] = key
    end
  end
  for _, key in ipairs(remove) do sh({ "plutil", "-remove", esc(key), tmp }) end
  local rest = rex.json.decode(sh({ "plutil", "-convert", "json", "-o", "-", tmp }))
  os.remove(tmp)
  for k, v in pairs(rest or {}) do prefs[k] = v end
  return prefs
end

-- The args that set stored value `v` with mapping `m`, or nil if it doesn't fit.
-- Enum fallback: stored camelCase -> snake_case, which is how Rex names its
-- enum choices. Invalid choices are rejected by the action at restore time,
-- never silently applied.
---@param m ClientSettingMapping
---@param v any
---@return table?
local function to_args(m, v)
  local arg = m.arg or "value"
  if m.kind == "bool" and type(v) == "boolean" then return { [arg] = v } end
  if m.kind == "number" and type(v) == "number" then return { [arg] = v * (m.scale or 1) } end
  if m.kind == "string" and type(v) == "string" then return { [arg] = v } end
  if m.kind == "enum" and type(v) == "string" then
    for choice, raw in pairs(m.raw or {}) do
      if raw == v then return { [arg] = choice } end
    end
    return { [arg] = (v:gsub("(%u)", function(c) return "_" .. c:lower() end)) }
  end
  return nil
end

-- Every action to perform for a saved file, as { action, args } in a stable order,
-- and the keys nothing restores.
---@param prefs table<string, any>
---@return { action: string, args: table }[], string[]
local function plan(prefs)
  local steps, left = {}, {}
  for key, v in pairs(prefs) do
    local m = MAP[key]
    local args = m and to_args(m, v)
    if args then
      steps[#steps + 1] = { action = m.action, args = args }
    elseif key == STATUS_KEY and type(v) == "table" then
      for status, fields in pairs(v) do
        local a = {}
        for stored, arg in pairs(STATUS_FIELDS) do
          if fields[stored] ~= nil then a[arg] = fields[stored] end
        end
        steps[#steps + 1] = { action = P .. "notifications.activity.status_" .. status, args = a }
      end
    else
      left[#left + 1] = key
    end
  end
  table.sort(steps, function(a, b) return a.action < b.action end)
  table.sort(left)
  return steps, left
end

-- The app to restore into: the client that ran the action if it is an app,
-- else the only connected app.
---@param ctx RexContext?
---@param want string?
---@return string
local function app_client(ctx, want)
  if want then return want end
  local list, err = rex.call("client.list")
  if not list then error(err, 0) end
  local apps = {}
  for _, c in ipairs(list.clients or {}) do
    if c.info and c.info.kind == "app" then
      if ctx and c.client_id == ctx.client_id then return c.client_id end
      apps[#apps + 1] = c.client_id
    end
  end
  if #apps ~= 1 then error(#apps .. " Rex apps are connected; pass client_id", 0) end
  return apps[1]
end

-- Live action metadata from the connected app, as action -> { arg -> schema }.
-- The schema carries each arg's type and, for enums, its list of choices.
---@return table<string, table<string, table>>
local function action_schemas(client_id)
  local res, err = rex.call("client.inspect", { client_id = client_id })
  if not res then error("client.inspect: " .. tostring(err), 0) end
  local schemas = {}
  for _, a in ipairs(res.actions or {}) do
    if type(a.name) == "string" then
      local props = a.args and a.args.properties or {}
      schemas[a.name] = props
    end
  end
  return schemas
end

-- Type name the schema uses for a mapping kind.
local SCHEMA_TYPE = { bool = "boolean", ["number"] = "number", string = "string", ["enum"] = "string" }

-- Verify MAP against live action metadata: every action exists, its arg exists
-- with the right type, enum choices in `raw` (and for keys stored here, the
-- stored value after camelCase conversion) are real choices. Returns a list of
-- problem strings, empty when the map checks out.
---@param prefs table<string, any>  the values stored on this machine, when known
---@return string[]
local function check_map(ctx, prefs)
  local schemas = action_schemas(app_client(ctx))
  local problems = {}
  for key, m in pairs(MAP) do
    local props = schemas[m.action]
    if not props then
      problems[#problems + 1] = key .. ": action " .. m.action .. " does not exist"
    else
      local arg = m.arg or "value"
      local spec = props[arg]
      if not spec then
        problems[#problems + 1] = key .. ": " .. m.action .. " has no arg " .. arg
      elseif spec.type and spec.type ~= SCHEMA_TYPE[m.kind] then
        problems[#problems + 1] = key .. ": " .. m.action .. " arg " .. arg .. " is " .. tostring(spec.type) .. ", map says " .. m.kind
      elseif m.kind == "enum" and spec.enum then
        for choice in pairs(m.raw or {}) do
          local ok
          for _, c in ipairs(spec.enum) do if c == choice then ok = true end end
          if not ok then
            problems[#problems + 1] = key .. ": raw choice " .. choice .. " not in " .. table.concat(spec.enum, "/")
          end
        end
        local v = prefs and prefs[key]
        if type(v) == "string" and not (m.raw and next(m.raw)) then
          local conv = (v:gsub("(%u)", function(c) return "_" .. c:lower() end))
          local ok
          for _, c in ipairs(spec.enum) do if c == conv then ok = true end end
          if not ok then
            problems[#problems + 1] = key .. ": stored " .. v .. " -> " .. conv .. " not in " .. table.concat(spec.enum, "/")
          end
        end
      end
    end
  end
  table.sort(problems)
  return problems
end

function M.save(ctx, args)
  args = args or {}
  local path = settings_path()
  local prefs = read_prefs()
  local doc = { domain = config.domain, prefs = prefs }
  local out = {}
  if config.shortcuts then
    local s = read_file(shortcuts_path())
    local app = s and rex.json.decode(s) or nil
    if config.shortcuts == "file" then
      doc.shortcuts = app
      local layer = app and app.layer or {}
      out.shortcuts = #(layer.bindings or {}) + #(layer.removals or {})
    else -- "lua"
      local lua_path = shortcuts_lua_path()
      local new = layer_entries(app and app.layer or {})
      local merged, added = merge_entries(read_shortcuts_lua(lua_path), new)
      local f = assert(io.open(lua_path, "w"))
      f:write(render_shortcuts_lua(merged))
      f:close()
      out.shortcuts = { file = lua_path, added = added, total = #merged }
    end
  end
  local f = assert(io.open(path, "w"))
  f:write(encode(doc), "\n")
  f:close()
  local steps, left = plan(prefs)
  out.path, out.restorable, out.record_only = path, #steps, left
  if args.check then
    local problems = check_map(ctx, prefs)
    if #problems > 0 then out.map_problems = problems end
  end
  return out
end

---@param ctx RexContext?
---@param args { dry_run?: boolean, client_id?: string }?
function M.restore(ctx, args)
  args = args or {}
  local doc = read_doc()
  local steps, left = plan(doc.prefs)
  local client_id = not args.dry_run and app_client(ctx, args.client_id) or nil
  local done, failed = {}, {}
  for _, s in ipairs(steps) do
    local line = s.action .. " " .. encode(s.args):gsub("%s+", " ")
    if args.dry_run then
      done[#done + 1] = line
    else
      local _, err = rex.client.perform({ client_id = client_id, action = s.action, args = s.args })
      if err ~= nil then failed[#failed + 1] = line .. ": " .. tostring(err) else done[#done + 1] = line end
    end
  end
  local out = { dry_run = args.dry_run or false, performed = done, failed = failed, not_restored = left }

  if type(doc.shortcuts) == "table" then
    if config.shortcuts == "file" then
      local path = shortcuts_path()
      if not args.dry_run then
        local old = config.backup and read_file(path)
        if old then
          local b = assert(io.open(path .. ".bak", "w"))
          b:write(old)
          b:close()
        end
        sh({ "mkdir", "-p", (path:gsub("/[^/]*$", "")) })
        local f = assert(io.open(path, "w"))
        f:write(encode(doc.shortcuts), "\n")
        f:close()
      end
      out.shortcuts = { file = path, backup = config.backup and (path .. ".bak") or nil, restart_rex = true }
    end
  end
  if config.shortcuts == "lua" then
    out.shortcuts = shortcuts_lua_path() .. " (loaded by your init.lua; nothing to restore)"
  end
  return out
end

---@param opts? { file?: string, domain?: string, shortcuts?: "file"|"lua"|false, shortcuts_file?: string, shortcuts_lua?: string, backup?: boolean }
function M.setup(opts)
  opts = opts or {}
  config.file = opts.file
  config.domain = opts.domain or config.domain
  if opts.shortcuts ~= nil then config.shortcuts = opts.shortcuts end
  config.shortcuts_file = opts.shortcuts_file
  config.shortcuts_lua = opts.shortcuts_lua
  if opts.backup ~= nil then config.backup = opts.backup end
  if config.shortcuts ~= "file" and config.shortcuts ~= "lua" and config.shortcuts ~= false then
    error("rex_client_settings: opts.shortcuts must be \"file\", \"lua\" or false", 0)
  end

  rex.action({
    name = "client_settings_save",
    title = "Client Settings: Save",
    category = "Settings",
    description = "Save this app's settings to the client settings JSON file.",
    args = {
      type = "object",
      properties = {
        check = { type = "boolean", description = "Also verify the setting map against live action metadata" },
      },
    },
    run = function(ctx, args) return M.save(ctx, args) end,
  })

  rex.action({
    name = "client_settings_restore",
    title = "Client Settings: Restore",
    category = "Settings",
    description = "Apply the saved client settings to this app with its setting actions.",
    args = {
      type = "object",
      properties = {
        dry_run = { type = "boolean", description = "List the actions without performing them" },
        client_id = { type = "string", description = "The app to restore into (default: this app)" },
      },
    },
    run = function(ctx, args) return M.restore(ctx, args) end,
  })
end

return M
