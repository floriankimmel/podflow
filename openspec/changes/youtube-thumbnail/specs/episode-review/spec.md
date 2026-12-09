# Spec Delta

## ADDED Requirements

### Requirement: Pick a YouTube thumbnail
The app SHALL let the user pick an optional YouTube thumbnail (PNG or JPEG) in the review, next to the Cover and the Featured image, and SHALL store it in the episode folder.

#### Scenario: Thumbnail picked
- **WHEN** the user picks a 1280×720 JPEG as YouTube thumbnail
- **THEN** the review shows it and the next publish run uploads it

#### Scenario: No thumbnail
- **WHEN** the user publishes without picking a YouTube thumbnail
- **THEN** publishing works as before and YouTube keeps its own thumbnail

#### Scenario: File too large
- **WHEN** the user picks an image larger than 2 MB
- **THEN** the app refuses it with a message and keeps the previous image

#### Scenario: Not 16:9
- **WHEN** the user picks an image that is not 16:9
- **THEN** the app accepts it and shows a warning

### Requirement: Reconnect YouTube from the review
The app SHALL tell the user in the review when the YouTube login has expired and SHALL offer to reconnect there, before publishing.

#### Scenario: Login expired
- **WHEN** a YouTube thumbnail is picked and the stored YouTube login was refused by Google
- **THEN** the review shows "YouTube-Verbindung abgelaufen, bitte neu verbinden" with a button to reconnect, and publishing stays possible
