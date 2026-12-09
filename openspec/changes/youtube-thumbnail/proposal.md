# Proposal: YouTube thumbnail (desktop 1.6)

## Why

The Cover is square, and Auphonic passes its Cover Image (API field `image`)
on to YouTube as the video's thumbnail; checked on episode #393, 2026-12-09.
YouTube therefore shows a square thumbnail. Auphonic has no separate
thumbnail field (the YouTube service only offers `privacy` and `category`).

## What Changes

- **New image in the Review**: a third, optional image row,
  "YouTube-Thumbnail" (16:9), next to Cover and Featured image.
- **`auphonic_cover` uploads the YouTube thumbnail** as Auphonic's Cover
  Image when one was picked, otherwise the Cover as today.
- The square Cover still goes to WordPress/Podlove (`poster`) through the
  CLI, so the feed and the website keep it.
- **Glossary**: new term **YouTube thumbnail**.

## Trade-off (accepted 2026-12-09)

Auphonic embeds the same image as artwork in the mp3/m4a files. With a
thumbnail picked, that artwork is 16:9. Apps that use the feed image (Apple
Podcasts, Spotify, Overcast) still show the square Cover; players that read
the file artwork show the thumbnail.

## Out of Scope

- The YouTube Data API and a Google login (dropped in favour of Auphonic).
- Generating the thumbnail from the Cover or the video.
- Changing the thumbnail of videos published before 1.6.

## Capabilities

- `episode-review`: pick the YouTube thumbnail.
- `episode-pipeline`: send it to Auphonic instead of the Cover.

## Impact

Desktop app and plugin only; no CLI, backend or Google Cloud setup.
