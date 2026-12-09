# Design: YouTube thumbnail

## Flow

1. Review: the host picks `youtube-thumbnail.<png|jpg>` (stored in the episode
   folder like the Cover, via `EpisodeStore.storeImage`).
2. Publish run, as the last step (after `scheduled`), once the video is on
   YouTube: `youtube_thumbnail` takes the video id from the URL and calls
   `youtube.sh thumbnail <video-id> <file>`.
3. `youtube.sh` (bash + curl + jq, like `auphonic.sh`):
   `POST https://www.googleapis.com/upload/youtube/v3/thumbnails/set?videoId=<id>`
   with `Authorization: Bearer $YOUTUBE_ACCESS_TOKEN` and the image as the
   body (`uploadType=media`). Tested against a stub in `Tests/plugin/run.sh`.

## Step rules

- No thumbnail file: `state.sh set youtube_thumbnail skipped`.
- No YouTube URL yet: fail with "YouTube-Link noch nicht verfügbar, später
  erneut versuchen" (same as `shownotes_youtube_link`); a retry picks up here.
- No `YOUTUBE_ACCESS_TOKEN`: fail with a hint to connect YouTube in the
  settings.
- A failed upload does not block anything: the step is last, so WordPress
  is already scheduled. It is marked failed with the reason, the app shows
  it, and a retry runs only this step.
- YouTube still processing the video: retry with a pause, like
  `auphonic.sh wait` (exit `3` = call again).
- Calling it again replaces the thumbnail; no marker needed.

## Image checks (in the app, on pick)

YouTube accepts JPG/PNG/GIF/BMP up to 2 MB; 1280×720 is recommended, 16:9.
- Over 2 MB: refuse with a message.
- Not 16:9: warn, but accept.

## OAuth

- OAuth client type "Desktop app"; loopback redirect `http://127.0.0.1:<port>`
  with PKCE, opened in the default browser (`ASWebAuthenticationSession`
  where it fits).
- Scope: `https://www.googleapis.com/auth/youtube.upload` (smallest scope that
  allows `thumbnails.set`; verify).
- Refresh token in the Keychain next to the other secrets
  (`SettingsStore`); never logged, never in `run.log` or the remote log.
- Access token fetched right before a publish run, passed only as env.

## Contract changes

- `PluginContract.swift`: step id `youtube_thumbnail`, file base
  `youtube-thumbnail`, env var `YOUTUBE_ACCESS_TOKEN`; `SKILL.md` heading in
  `PipelineStage.all` order. `PluginContractTests` must stay green.
- `EpisodeStore.ImageSlot.youtubeThumbnail`; review draft gets
  `youtubeThumbnailFile`.
- `Tests/fixtures/step-report.json` only if the step list is part of it.

## Open questions

1. **OAuth consent screen**: an app in "Testing" mode issues refresh tokens
   that expire after 7 days, and `youtube.upload` is a sensitive scope that
   needs Google verification to leave Testing. Options: live with weekly
   re-login, go through verification, or use an Internal (Workspace) app if
   the channel belongs to a Workspace account. Decide before building.
2. **Which account** (decided 2026-12-09): one shared Google account that
   manages the channel. Each host logs in with it once on their own Mac; each
   app keeps its own refresh token in its Keychain. Nothing goes through the
   backend.
3. **Channel** (2026-12-09): probably verified already; confirm in task 1.3.
4. **Failure policy** (decided 2026-12-09): a failed thumbnail upload does
   not block WordPress; report only.
5. **Timing** (decided 2026-12-09): upload after the video is on YouTube;
   retry while YouTube still processes it. Measure the delay in task 1.3.
