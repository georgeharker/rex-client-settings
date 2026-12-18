# rex-client-settings

A [Rex](https://www.superlogical.com/rex) plugin that saves Rex.app's settings to a JSON file you can
keep in your dotfiles, and restores them on another Mac.

- **Client Settings: Save** (`client_settings_save`) writes the app's stored preferences, as stored,
  to the JSON file. Machine state (window frames, last session, sync servers, update checks) is left out.
- **Client Settings: Restore** (`client_settings_restore`, `dry_run=true` to preview) applies them
  using the app's own `client.setting.*` actions. It never writes the preferences directly.
  Stored keys with no setting action stay in the file as a record and are listed as not restored.

Rex has no API to read client settings yet, so saving reads `defaults export com.superlogical.rex`.

## Shortcuts

Shortcuts you change in the app's Settings window aren't in its preferences. The app keeps them in
`~/Library/Application Support/com.superlogical.rex/Shortcuts/shortcuts.json`, and no API can set
them. The `shortcuts` option picks how they're kept:

- `"file"` (the default): Save copies the app's file into the JSON, under `shortcuts`. Restore
  writes it back, keeping the old one as `shortcuts.json.bak` unless `backup = false`. Restart Rex
  to load it.
- `"lua"`: Save merges them into a Lua file of `rex.unbind` / `rex.bind` lines
  (`~/.config/rex/shortcuts.lua` by default), which your `init.lua` loads:

  ```lua
  require("shortcuts")
  ```

  The shortcuts are then ordinary config: `rex keymap` shows `shortcuts.lua:6` as their source, and
  bindings after the `require` win over them. Save adds new shortcuts and keeps everything already
  in the file, including your edits, so once saved you can clear them in the Settings window and
  they aren't bound twice. To drop one, clear it in the Settings window and delete its line.
  Comments in the file aren't kept. Restore does nothing with shortcuts in this mode.
- `false`: shortcuts are ignored.

## Options

| Option           | Default | Description |
|------------------|---------|-------------|
| `file`           | `~/.config/rex/client-settings.json` | The JSON file. Writes follow symlinks. |
| `domain`         | `com.superlogical.rex` | The app's preferences domain. |
| `shortcuts`      | `"file"` | `"file"`, `"lua"` or `false`. See [Shortcuts](#shortcuts). |
| `shortcuts_file` | `~/Library/Application Support/<domain>/Shortcuts/shortcuts.json` | The app's shortcuts file. |
| `shortcuts_lua`  | `~/.config/rex/shortcuts.lua` | The generated Lua file, for `shortcuts = "lua"`. Writes follow symlinks. |
| `backup`         | `true` | With `shortcuts = "file"`, keep the file Restore replaces as `shortcuts.json.bak`. |
