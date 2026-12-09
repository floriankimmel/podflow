# Proposal: YouTube thumbnail (desktop 1.6)

## Why

The Cover is square. Auphonic uses it as the artwork of the audio files, and
for a video input it does not say what YouTube shows as the thumbnail. Its API
has no field for a separate YouTube thumbnail (checked against
`help/api/details.html`, `complex.html`, `update.html`, 2026-12-09). Today the
hosts set the 16:9 thumbnail by hand in YouTube Studio after publishing, or
live with whatever YouTube picks.

## What Changes

- **New image in the Review**: a third image row, "YouTube-Thumbnail", next to
  Cover and Featured image. It is optional: without it, publishing works as
  today and YouTube keeps its own thumbnail.
- **New publish step `youtube_thumbnail`** after `auphonic_publish`: once the
  YouTube URL is known, it uploads the image with the YouTube Data API
  (`thumbnails.set`). It is skipped when no thumbnail was picked.
- **Google login in the app**: Settings get a "Mit YouTube verbinden" button
  (OAuth 2.0 for installed apps, loopback redirect + PKCE). The refresh token
  is stored in the Keychain. Before a publish run the app trades it for a
  short-lived access token and passes it to the plugin as
  `YOUTUBE_ACCESS_TOKEN`.
- **Glossary**: new term **YouTube thumbnail** (16:9 image shown for the video
  on YouTube); the Cover keeps "thumbnail" in its _Avoid_ list.

## Out of Scope

- Uploading the video to YouTube ourselves; Auphonic keeps doing that.
- Setting title, description or tags through the YouTube API (Auphonic does).
- Generating the thumbnail from the Cover or the video.
- Changing the thumbnail of videos published before 1.6.

## Capabilities

- `episode-review`: pick the YouTube thumbnail.
- `episode-pipeline`: upload it after the video is on YouTube.

## Impact

- Desktop app and plugin only; no CLI or backend change.
- A Google Cloud project with the YouTube Data API v3 and an OAuth client
  ("Desktop app") is needed. See the open questions in `design.md`.
