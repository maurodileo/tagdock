# TagDock

TagDock is a macOS app for Apple silicon Macs that lets you edit MP3 metadata, including song titles, artists, and album names, to keep your music library organized.

Open a folder, optionally include its subfolders, and edit tags or artwork in the table or sidebar. Enter, Tab, or clicking away saves an edit. Escape cancels it. TagDock remembers the column layout and the last folder. Bulk cleanup previews affected files and protects recognized Serato data and artwork.

Enable the optional File Format and Bitrate columns in the column picker. Other supported audio files appear read-only for format and bitrate checks. See the local MCP setup guide in [English](TagDock-MCP-Setup.md) or [Deutsch](TagDock-MCP-Setup.de.md) to use TagDock from ChatGPT desktop or Codex.

## Install

Download the app ZIP from Releases, unzip it, and open Tagdock.app in Finder. You can move it to Applications. Requires macOS 12 or later on Apple silicon. The bundle is ad hoc signed.

## Build

From the repository root, run:

```sh
python3 native/build_bundle.py
```

The Python 3 builder uses the standard library to assemble the arm64 AppKit/WebKit launcher and bundle the local Perl service and web interface. It writes `build/Tagdock.app` and `Tagdock-Mac.zip`.

## Test

After building, run the following with Perl, Python 3 and Node.js installed:

```sh
python3 checks/make_fixtures.py
python3 checks/run-grid.py
python3 checks/cleanup.py
python3 checks/locks.py
python3 checks/mcp.py
python3 checks/upgrade.py
python3 checks/audio-info.py
```

The checks use generated fixtures in a disposable music directory.
