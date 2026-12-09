# Tasks

## 1. Decide and verify

- [x] 1.1 Decide the open questions in `design.md` (Testing mode, shared Gmail account, non-blocking, after upload).
- [ ] 1.2 Set up the Google Cloud project by hand with the shared account: YouTube Data API v3; consent screen External + Testing, shared account as test user, scope `youtube.upload`; OAuth client "Desktop app". Client secret into the Keychain, not the repo.
- [ ] 1.3 Verify by hand with a test token: `thumbnails.set` with scope `youtube.upload` on a fresh Auphonic upload, how soon after the upload it works, and that the channel is verified for custom thumbnails.

## 2. Plugin

- [ ] 2.1 `scripts/youtube.sh thumbnail <video-id> <file>` (bash + curl + jq); stub test in `Tests/plugin/run.sh` (success, HTTP error, missing token).
- [ ] 2.2 `SKILL.md`: step `youtube_thumbnail` as the last publish step (after `scheduled`), rules from `design.md`.
- [ ] 2.3 `PluginContract.swift`: step id, file base, env var; `PluginContractTests` green.

## 3. App

- [ ] 3.1 `ImageSlot.youtubeThumbnail`, draft field, third image row in `ReviewView` with size check and 16:9 warning.
- [ ] 3.2 OAuth login in Settings (loopback + PKCE), refresh token in the Keychain, disconnect button.
- [ ] 3.3 Handle an expired login (`invalid_grant`): hint and "Neu verbinden" in the Review, run without token. Fetch an access token before a publish run and pass `YOUTUBE_ACCESS_TOKEN`; keep it out of logs.
- [ ] 3.4 Tests: `ReviewSession` image slot, token never in `run.log`.

## 4. Docs and release

- [ ] 4.1 `GLOSSARY.md`: add **YouTube thumbnail**.
- [ ] 4.2 `desktop/README.md`: YouTube connection in the setup.
- [ ] 4.3 Release 1.6.0.
