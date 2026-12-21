# StreamDeck Plugin Manager

A very light Windows tool for turning Elgato Stream Deck plugins on and off without uninstalling them. Disabled plugins don't load or run. It's a single PowerShell script with nothing to install.

![StreamDeck Plugin Manager window](docs/screenshot.png)

## Requirements

- Windows with the Stream Deck app
- Windows PowerShell 5.1 (included with Windows)

## Use

1. Download this repo and double-click **`StreamDeckPlugins.cmd`**.
2. Uncheck the plugins you want to disable, check the ones you want to enable.
3. Click **Apply & restart Stream Deck**.

The list also shows how many of your keys use each plugin. Click a column header to sort, and hover over a plugin to see which profiles it's used in.

## How it works

Disabling a plugin moves its folder from `%APPDATA%\Elgato\StreamDeck\Plugins` to `Plugins-disabled` next to it, and enabling moves it back. No plugin files are deleted.

Apply closes Stream Deck, stops any process still running from the plugins being moved, moves the folders, and starts Stream Deck again in the tray if it was running.

If an older copy or leftover files of a plugin are in the way, they're kept in `Plugins-disabled\_replaced copies`.

## Good to know

- Not listed: leftover folders with no `manifest.json` (Stream Deck can't load them), and the plugins bundled with Stream Deck (Tutorial, Icon Library), which it reinstalls on startup.
- Marketplace plugins have encrypted manifests, so their version may be blank. Their names are read from Stream Deck's logs and profiles, and remembered in `plugin-names.json`.

Not affiliated with Elgato.
