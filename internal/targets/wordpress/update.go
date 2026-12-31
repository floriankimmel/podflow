package wordpress

import (
	"errors"
	"fmt"
)

// ErrNotPublished means the episode has no website post to update yet.
var ErrNotPublished = errors.New("wordpress: the episode has no website post yet")

// UpdateImages uploads the featured image again and sets it and the Cover on
// an existing post. Nothing else on the post is touched, so texts and dates
// edited in WordPress stay. It returns ids with the new featured media id.
func UpdateImages(site Site, post Post, ids IDs) (IDs, error) {
	if ids.WordpressID == "" || ids.PodloveID == "" {
		return ids, ErrNotPublished
	}
	api := client{site: site}

	fmt.Println(" Uploading featured image")
	mediaID, err := api.uploadImage(post.Title, post.FeaturedImageFile)
	if err != nil {
		return ids, err
	}
	fmt.Println(" Setting featured image")
	if err := api.wordpressPost(ids.WordpressID)(map[string]any{featuredMediaKey: mediaID}); err != nil {
		return ids, fmt.Errorf("wordpress: set featured image: %w", err)
	}
	ids.FeaturedMediaID = mediaID

	fmt.Println(" Setting poster")
	if err := api.podloveEpisode(ids.PodloveID)(posterFields(post.CoverURL)); err != nil {
		return ids, fmt.Errorf("wordpress: set poster: %w", err)
	}
	return ids, nil
}

const featuredMediaKey = "featured_media"

// posterFields are the Podlove fields that hold the Cover's URL.
func posterFields(coverURL string) map[string]any {
	return map[string]any{"poster": coverURL, "episode_poster": coverURL}
}
