# Spec Delta

## ADDED Requirements

### Requirement: Upload the YouTube thumbnail
The publish run SHALL upload the picked YouTube thumbnail to the episode's YouTube video as the last publish step, once the video is on YouTube, using the YouTube Data API with a token the app provides.

#### Scenario: Thumbnail uploaded
- **WHEN** a YouTube thumbnail was picked and the YouTube URL is known
- **THEN** the step `youtube_thumbnail` sets it as the video's thumbnail and is marked done

#### Scenario: Nothing picked
- **WHEN** no YouTube thumbnail was picked
- **THEN** the step `youtube_thumbnail` is marked skipped

#### Scenario: Not connected
- **WHEN** a thumbnail was picked but the app has no YouTube login
- **THEN** the step fails with a hint to connect YouTube in the settings, and a retry after connecting uploads it

#### Scenario: Retry
- **WHEN** the step runs again for an episode whose thumbnail was already set
- **THEN** it uploads the thumbnail again without error

#### Scenario: Upload fails
- **WHEN** the thumbnail upload fails
- **THEN** the episode is still scheduled on WordPress, the step `youtube_thumbnail` is marked failed with the reason, and a retry runs only this step
