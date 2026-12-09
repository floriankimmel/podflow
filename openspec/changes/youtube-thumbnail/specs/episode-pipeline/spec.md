# Spec Delta

## ADDED Requirements

### Requirement: Set the Auphonic cover image
The publish step `auphonic_cover` SHALL upload the YouTube thumbnail as Auphonic's cover image when one was picked, and the Cover otherwise. The Cover SHALL still be used as the WordPress/Podlove poster.

#### Scenario: Thumbnail picked
- **WHEN** the episode folder has `youtube-thumbnail.jpg` and `cover.png`
- **THEN** `auphonic_cover` uploads `youtube-thumbnail.jpg`, and the WordPress post uses `cover.png` as poster

#### Scenario: No thumbnail
- **WHEN** the episode folder has only `cover.png`
- **THEN** `auphonic_cover` uploads `cover.png`
