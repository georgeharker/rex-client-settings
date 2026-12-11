# rex-client-settings

A [Rex](https://www.superlogical.com/rex) plugin that saves Rex.app's settings to a JSON file you can
keep in your dotfiles, and restores them on another Mac.

- **Client Settings: Save** (`client_settings_save`) writes the app's stored preferences, as stored,
  to the JSON file. Machine state (window frames, last session, sync servers, update checks) is left out.
- **Client Settings: Restore** (`client_settings_restore`, `dry_run=true` to preview) applies them
  using the app's own `client.setting.*` actions. It never writes the preferences directly.
  Stored keys with no setting action stay in the file as a record and are listed as not restored.

Rex has no API to read client settings yet, so saving reads `defaults export com.superlogical.rex`.

## Install with Amber

```lua
amber.setup({
  plugins = {
    { "georgeharker/rex-client-settings", main = "rex_client_settings",
      opts = { file = os.getenv("HOME") .. "/.dotfiles/rex/client-settings.json" } },
  },
})
```

Options: `file` (default: `~/.config/rex/client-settings.json` (writes follow symlinks)), `domain`
(default `com.superlogical.rex`).
