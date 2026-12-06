# Changelog

## 1.0.1

### Added

- Edit MP3 ratings with five stars in the table or sidebar. A separate control clears the rating.
- Import explicit track ratings from an Apple Music library XML export. TagDock matches local files by path and previews the number of changes. After confirmation, it writes the ratings to ID3 POPM frames and preserves other applications' frames and play counters.

### Fixed

- Decode numeric ID3 genres such as `(18)` to their names, including `Techno`.
- Keep the table hidden until the folder has fully loaded, with progress shown in the meantime.
- Use thinner outlines for unfilled stars to distinguish them from filled stars.
