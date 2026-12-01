# NoMusic

A tiny macOS menu bar app that stops Apple Music from launching.

Whenever Music (or legacy iTunes) starts — from the keyboard Play key, AirPods,
Bluetooth headphones, or anything else — NoMusic force-quits it immediately.
Optionally it can open another app (e.g. Spotify) in its place.

## Features

- **Block Apple Music**: toggle blocking on or off from the menu bar.
- **Launch at Login**: registers itself as a login item on first run; toggle from the menu.
- **Open Instead…**: pick an app to open whenever Music tries to launch.
- **Hide Menu Bar Icon**: run invisibly in the background. To bring the icon
  back, open NoMusic again from Applications, Spotlight or Launchpad.

## Requirements

- macOS 14 (Sonoma) or later
- Xcode or the Xcode Command Line Tools (`xcode-select --install`) to build

## Build and install

```sh
./build.sh            # builds build/NoMusic.app (universal: arm64 + x86_64)
./build.sh install    # builds, copies to /Applications, and launches it
```

The app is ad-hoc signed, which is fine for running on your own Mac.

## Settings

Settings are stored in the `com.local.NoMusic` defaults domain and can also be
changed from the terminal:

```sh
defaults write com.local.NoMusic enabled -bool false               # stop blocking
defaults write com.local.NoMusic hideMenuBarIcon -bool false       # show icon again
defaults write com.local.NoMusic replacement "/Applications/Spotify.app"
defaults delete com.local.NoMusic replacement
```

Restart NoMusic after changing settings this way.

## Uninstall

1. Choose **Launch at Login** in the menu to turn it off, then **Quit NoMusic**.
2. Delete `/Applications/NoMusic.app`.
3. Optionally remove settings: `defaults delete com.local.NoMusic`.

## How it works

NoMusic listens for `NSWorkspace` app-launch notifications and calls
`forceTerminate()` on any app whose bundle identifier is `com.apple.Music` or
`com.apple.iTunes`. Login-at-startup uses `SMAppService.mainApp`.

## License

[MIT](LICENSE)
