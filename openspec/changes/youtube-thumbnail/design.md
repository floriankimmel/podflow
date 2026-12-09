# Design: YouTube thumbnail

## Flow

1. Review: the host picks `youtube-thumbnail.<png|jpg>`, stored in the
   episode folder like the Cover (`EpisodeStore.storeImage`, new
   `ImageSlot.youtubeThumbnail`, draft field `youtubeThumbnailFile`).
2. Publish run, step `auphonic_cover`: upload the file whose name starts with
   `youtube-thumbnail.` if there is one, else the one starting with `cover.`,
   via `auphonic.sh cover <uuid> <file>` (no script change).
3. `auphonic_publish` as today: `ready` reprocesses, then publish. Auphonic
   hands the image to YouTube as the thumbnail.

The publish gate does not change: Cover and Featured image stay required,
the thumbnail is optional.

## Image checks (in the app, on pick)

YouTube accepts JPG/PNG up to 2 MB as a thumbnail; 1280×720 is recommended.
- Over 2 MB: refuse with a message, keep the previous image.
- Not 16:9: warn, but accept.

## Contract changes

- `PluginContract.swift`: file base `youtube-thumbnail` (`EpisodeFile`);
  `SKILL.md` names it in `auphonic_cover`. `PluginContractTests` stays green.
- No new step id, env var or fixture change.

## Open questions

1. Does Auphonic pass a 16:9 image to YouTube unchanged, or crop/letterbox
   it to a square? Check on the first episode with a thumbnail (task 1.1).

## Dropped (2026-12-09)

The first version of this plan uploaded the thumbnail with the YouTube Data
API (`thumbnails.set`) and an OAuth login on a shared Gmail account in
Testing mode (refresh token expiring every 7 days). Dropped once it was
clear that Auphonic passes its Cover Image on to YouTube.
