package cmd_test

import (
	"errors"
	"os"
	"path/filepath"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"

	cmd "github.com/floriankimmel/podflow/internal/commands"
	config "github.com/floriankimmel/podflow/internal/configuration"
	state "github.com/floriankimmel/podflow/internal/state"
	"github.com/floriankimmel/podflow/internal/targets/wordpress"
)

var _ = Describe("update-images", func() {
	var dir string
	var site *wordpress.WordpressTestServer
	var input cmd.EpisodeInput
	var stateIo folderState
	var uploads []config.FTP
	upload := func(step config.Step) error { uploads = append(uploads, step.FTP); return nil }

	published := state.State{
		Metadata:             state.Metadata{EpisodeNumber: "371", Title: "Großglockner", ReleaseDate: "2026-11-27 09:00:00"},
		FTPUploaded:          true,
		WordpressBlogCreated: true,
		Wordpress:            state.Wordpress{WordpressID: "4", PodloveID: "2", FeaturedMediaID: "3"},
	}

	BeforeEach(func() {
		dir = filepath.Join(GinkgoT().TempDir(), "371")
		Expect(os.MkdirAll(dir, 0755)).To(Succeed())
		for _, name := range []string{"cover.png", "wordpress.jpg"} {
			Expect(os.WriteFile(filepath.Join(dir, name), []byte("x"), 0600)).To(Succeed())
		}
		GinkgoT().Setenv("WP_KEY", "wp")
		GinkgoT().Setenv("FTP_USER", "user")
		GinkgoT().Setenv("FTP_PWD", "pwd")
		site = wordpress.CreateWordPressTestServer("4", "2", "9")
		DeferCleanup(site.Server.Close)

		var err error
		input, err = cmd.ReadEpisodeInput(publishFixture)
		Expect(err).ToNot(HaveOccurred())
		input.WordpressServer = site.Server.URL
		uploads = nil
		stateIo = folderState{dir: dir}
		Expect(stateIo.Write(published)).To(Succeed())

		previous, err := os.Getwd()
		Expect(err).ToNot(HaveOccurred())
		Expect(os.Chdir(dir)).To(Succeed())
		DeferCleanup(os.Chdir, previous)
	})

	It("replaces both images although publishing is done", func() {
		Expect(cmd.UpdateImagesWith(input, stateIo, dir, upload)).To(Succeed())

		Expect(uploads).To(HaveLen(1))
		Expect(uploads[0].Username).To(Equal("user"))
		Expect(uploads[0].Files).To(Equal([]config.FtpFile{{Source: "cover.png", Target: "371_grossglockner.png"}}))
		Expect(site.Requests("/wp-json/wp/v2/media")).To(HaveLen(1))
		Expect(site.Field(site.PodloveEpisodePath(), "episode_poster")).
			To(Equal("http://files.example.test/data/371_grossglockner.png"))

		saved, err := stateIo.Read()
		Expect(err).ToNot(HaveOccurred())
		expected := published
		expected.Wordpress.FeaturedMediaID = "9"
		Expect(saved).To(Equal(expected))
	})

	It("changes nothing on the post but the images", func() {
		Expect(cmd.UpdateImagesWith(input, stateIo, dir, upload)).To(Succeed())

		Expect(site.Requests(site.CreatePath())).To(BeEmpty())
		posts := site.Requests(site.PostPath())
		Expect(posts).To(HaveLen(1))
		Expect(posts[0].Fields).To(Equal(map[string]any{"featured_media": "9"}))
		Expect(site.Requests(site.PodloveEpisodePath())).To(HaveLen(1))
	})

	It("refuses an episode without a website post before uploading", func() {
		Expect(stateIo.Write(state.State{})).To(Succeed())
		Expect(cmd.UpdateImagesWith(input, stateIo, dir, upload)).To(MatchError(wordpress.ErrNotPublished))
		Expect(uploads).To(BeEmpty())
		Expect(site.Requests()).To(BeEmpty())
	})

	It("refuses a missing image before uploading", func() {
		Expect(os.Remove(filepath.Join(dir, "wordpress.jpg"))).To(Succeed())
		Expect(cmd.UpdateImagesWith(input, stateIo, dir, upload)).To(MatchError(os.ErrNotExist))
		Expect(uploads).To(BeEmpty())
	})

	It("leaves the post alone when the cover upload fails", func() {
		failing := func(config.Step) error { return errors.New("530 login incorrect") }
		Expect(cmd.UpdateImagesWith(input, stateIo, dir, failing)).To(MatchError(ContainSubstring("530 login incorrect")))
		Expect(site.Requests()).To(BeEmpty())
	})
})
