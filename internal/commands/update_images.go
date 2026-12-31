package cmd

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"

	config "github.com/floriankimmel/podflow/internal/configuration"
	"github.com/floriankimmel/podflow/internal/state"
	"github.com/floriankimmel/podflow/internal/targets"
	"github.com/floriankimmel/podflow/internal/targets/wordpress"
)

// UpdateImages replaces the Cover and the featured image of an episode that
// is already published: `podflow update-images <publish.json>`. It ignores the
// done flags of the publish steps and changes nothing but the images.
func UpdateImages(input EpisodeInput, stateIo state.StateReaderWriter, workingDir string) error {
	return updateImages(input, stateIo, workingDir, targets.FtpUpload)
}

func updateImages(
	input EpisodeInput,
	stateIo state.StateReaderWriter,
	workingDir string,
	uploadCover func(config.Step) error,
) error {
	current, err := stateIo.Read()
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	ids := wordpress.IDs{
		PodloveID:       current.Wordpress.PodloveID,
		WordpressID:     current.Wordpress.WordpressID,
		FeaturedMediaID: current.Wordpress.FeaturedMediaID,
	}
	// Check everything before the first upload, so a refusal changes nothing.
	if ids.WordpressID == "" || ids.PodloveID == "" {
		return wordpress.ErrNotPublished
	}
	for _, name := range []string{input.CoverFile, input.FeaturedImageFile} {
		if _, err := os.Stat(filepath.Join(workingDir, name)); err != nil {
			return err
		}
	}

	cfg := config.ReplacePlaceholders(input.Configuration(), config.ReplacementValues{
		EpisodeNumber: input.EpisodeNumber,
		FolderName:    filepath.Base(workingDir),
	})
	fmt.Println(" Uploading cover")
	if err := uploadCover(cfg.Steps[0]); err != nil {
		return fmt.Errorf("ftp: upload cover: %w", err)
	}

	wp := cfg.Steps[1].Wordpress
	ids, err = wordpress.UpdateImages(
		wordpress.Site{Server: wp.Server, APIKey: wp.APIKey},
		wordpress.Post{Title: input.Title, FeaturedImageFile: wp.Image, CoverURL: wp.Poster},
		ids,
	)
	// Keep a new media id even when setting the poster failed afterwards.
	if ids.FeaturedMediaID != current.Wordpress.FeaturedMediaID {
		current.Wordpress.FeaturedMediaID = ids.FeaturedMediaID
		if writeErr := stateIo.Write(current); writeErr != nil {
			return errors.Join(err, writeErr)
		}
	}
	return err
}
