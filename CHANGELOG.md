# Changelog

## 1.0.3

### Added

- Settings and Help in the top toolbar. Settings gathers the ChatGPT connection, Apple Music ratings import, and tag cleanup. Help includes keyboard shortcuts, version information, and project links.
- German and English interface languages with a saved override. The default uses German for German system languages and English otherwise.

- Check GitHub for newer releases at startup and offer an in-app update with download verification and restart.

### Fixed

- Dim the app behind every dialog and the column menu. Click outside to dismiss them. Settings and Help have a close button in their title bars.
- Show the filename in the title column for read-only audio formats without title tags. An MP3-only display setting can hide other formats.

## 1.0.2

### Added

- Optional File Format and Bitrate columns. Browse MP3, M4A, AAC, FLAC, WAV, AIFF, and CAF files and sort by bitrate. Tag editing remains available for MP3.
- Local MCP integration and in-app setup for ChatGPT desktop and Codex. Search MP3 tags, preview changes, and write approved changes with verified file backups.
- Upgrade individual ID3v2.2 files to ID3v2.4 while verifying a full backup and preserving transferable metadata. Unsupported legacy fields are reported and retained in the backup.

## 1.0.1

### Added

- Edit MP3 ratings with five stars in the table or sidebar. A separate control clears the rating.
- Import explicit track ratings from an Apple Music library XML export. TagDock matches local files by path and previews the number of changes. After confirmation, it writes the ratings to ID3 POPM frames and preserves other applications' frames and play counters.

### Fixed

- Decode numeric ID3 genres such as `(18)` to their names, including `Techno`.
- Keep the table hidden until the folder has fully loaded, with progress shown in the meantime.
- Use thinner outlines for unfilled stars to distinguish them from filled stars.
