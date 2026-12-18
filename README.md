# ⬡ Hexon

**The black browser for Mac.** Fast, private and quiet: no ads, no trackers, no white flashes.

**[Website](https://kingsgames1.github.io/hexon/) · [Download for Mac](https://github.com/kingsgames1/hexon/releases/latest/download/Hexon.zip)**

## Features

- **Black everywhere:** window, tabs, start page and loading screens.
- **Hexon Shield:** 130,000+ ad and tracker rules from EasyList, EasyPrivacy and Peter Lowe's list, updated automatically.
- **YouTube ad removal.**
- **HTTPS-Only Mode:** with a warning before any insecure site.
- **Private windows:** nothing saved after you close them.
- **Clean links:** strips `utm_*`, `fbclid`, `gclid` and other tracking codes.
- **Safety:** phishing and malware warnings, download confirmation, and camera/mic permission prompts.
- **Private search:** Brave Search by default; DuckDuckGo, Startpage or Google available.

## Install

1. Download [Hexon.zip](https://github.com/kingsgames1/hexon/releases/latest/download/Hexon.zip) and unzip it.
2. Drag **Hexon** into **Applications**.
3. The first time, **right-click → Open**. (Hexon isn't signed with a paid Apple certificate. If macOS blocks it, go to **System Settings → Privacy & Security → Open Anyway**.)

Requires macOS 13 or later.

## Build from source

You only need the Xcode command-line tools (`xcode-select --install`).

```bash
./build.sh
open build/Hexon.app
```

The source is in `Sources/`:
- `main.swift`: browser window, tabs and menus
- `Privacy.swift`: the shield and its settings
- `FilterLists.swift`: the ad-block lists
- `HexonSearch.swift`: the optional Hexon Search page, which needs a Brave Search API key
