## Requirements

- macOS 26 or later.
- Nothing else. The app does not use FFmpeg or any other tool.

It is built for Apple silicon and Intel, but has not been tested on an Intel Mac.

## With Homebrew

```bash
brew tap juanra/tap
brew trust --cask juanra/tap/audiobook-forge
brew install --cask juanra/tap/audiobook-forge
```

Homebrew asks you to trust any cask that is not its own, which is what the second line does.

Homebrew leaves the updates to the app. To update it with Homebrew instead:

```bash
brew update
brew upgrade --cask --greedy audiobook-forge
```

## Updates

The app updates itself. The second time you open it, it asks whether to look for new versions by itself, once a day. You can change that in Settings > General, or choose **Audiobook Forge > Check for Updates…** at any time. Nothing is installed without asking, unless you tell it to.

**Help > What’s New** says what changed in the version you have.

## By hand

1. Download the zip from the [latest release](https://github.com/juanra/audiobook-forge-mac/releases/latest).
2. Unzip it and move **Audiobook Forge** to Applications.
3. Open it. macOS says that it was downloaded from the internet and that Apple found no malicious software. Click **Open**.

To update it, quit the app and replace it with the new one. Your list and settings are kept.

## Removing it

```bash
brew uninstall --cask audiobook-forge
```

Or move the app to the Trash. Your audiobooks stay where they are.

`brew uninstall --zap --cask audiobook-forge` also removes the settings and the list of books, with the edits that were not converted yet.
