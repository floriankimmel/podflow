# Tasks

## 1. Verify

- [ ] 1.1 On the first episode with a thumbnail: check in YouTube Studio that the 16:9 image arrives uncropped (open question 1).

## 2. Plugin

- [ ] 2.1 `SKILL.md` `auphonic_cover`: prefer `youtube-thumbnail.*`, fall back to `cover.*`.
- [ ] 2.2 `PluginContract.swift`: `EpisodeFile.youtubeThumbnailBase`; `PluginContractTests` green.

## 3. App

- [ ] 3.1 `ImageSlot.youtubeThumbnail`, draft field, third image row in `ReviewView` with the 2 MB check and the 16:9 warning.
- [ ] 3.2 Tests: `EpisodeStore` stores/replaces the thumbnail, `ReviewSession` keeps publishing possible without it.

## 4. Docs and release

- [ ] 4.1 `GLOSSARY.md`: add **YouTube thumbnail** (16:9 image YouTube shows for the video; sent through Auphonic).
- [ ] 4.2 Release 1.6.0.
