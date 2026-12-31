package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"html/template"
	"io"
	"net/http"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
)

type object = map[string]any

// upload is a file a service was sent.
type upload struct {
	Name    string `json:"name"`
	SHA256  string `json:"sha256"`
	Bytes   int    `json:"bytes"`
	content []byte
}

// Auphonic's production status codes, as far as the scripts use them.
const (
	statusUpload     = 0
	statusDone       = 3
	statusProcessing = 4
	statusChanged    = 15
)

var statusNames = map[int]string{
	statusUpload: "File Upload", statusDone: "Done", statusProcessing: "Audio Processing", statusChanged: "Production Changed",
}

type production struct {
	UUID     string  `json:"uuid"`
	Status   int     `json:"status"`
	Metadata object  `json:"metadata"`
	Input    *upload `json:"input"`
	// Image is the artwork of the audio files and the YouTube thumbnail.
	Image *upload `json:"image"`
	// PublishedImage is what YouTube got when the production was released.
	PublishedImage *upload `json:"publishedImage"`
	Published      int     `json:"published"`
	polls          int
}

// post is a WordPress episode with its Podlove episode; both share the ID.
type post struct {
	ID            int     `json:"id"`
	WordPress     object  `json:"wordpress"`
	Podlove       object  `json:"podlove"`
	Chapters      any     `json:"chapters"`
	FeaturedImage *upload `json:"featuredImage"`
	Writes        int     `json:"writes"`
}

type failure struct {
	Match string `json:"match"`
	Times int    `json:"times"`
}

type web struct {
	base, ftpRoot string

	mu          sync.Mutex
	productions []*production
	posts       []*post
	media       []*upload
	failure     failure
}

func newWeb(base, ftpRoot string) http.Handler {
	s := &web{base: base, ftpRoot: ftpRoot}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /sim/state", s.state)
	mux.HandleFunc("POST /sim/fail", s.fail)
	mux.HandleFunc("GET /sim/media/{id}", s.showMedia)
	mux.HandleFunc("GET /sim/transcript.txt", func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprintln(w, "Hallo und willkommen zur simulierten Folge.")
	})
	mux.HandleFunc("GET /{$}", s.page)
	mux.Handle("GET /data/", http.StripPrefix("/data/", http.FileServer(http.Dir(ftpRoot))))

	mux.HandleFunc("POST /api/productions.json", s.auphonic(s.createProduction))
	mux.HandleFunc("GET /api/production/{file}", s.auphonic(s.readProduction))
	mux.HandleFunc("POST /api/production/{file}", s.auphonic(s.changeProduction))
	mux.HandleFunc("POST /api/production/{uuid}/{action}", s.auphonic(s.productionAction))

	mux.HandleFunc("GET /wp-json/wp/v2/episodes", s.listPosts)
	mux.HandleFunc("POST /wp-json/podlove/v2/episodes/{$}", s.wordpress(s.createPost))
	mux.HandleFunc("GET /wp-json/podlove/v2/episodes/{id}", s.wordpress(s.readPost))
	mux.HandleFunc("POST /wp-json/podlove/v2/episodes/{id}", s.wordpress(s.writePodlove))
	mux.HandleFunc("POST /wp-json/podlove/v2/episodes/{id}/media/{asset}/enable", s.wordpress(s.readPost))
	mux.HandleFunc("PUT /wp-json/podlove/v2/chapters/{id}", s.wordpress(s.writeChapters))
	mux.HandleFunc("POST /wp-json/wp/v2/episodes/{id}", s.wordpress(s.writePost))
	mux.HandleFunc("POST /wp-json/wp/v2/media", s.wordpress(s.createMedia))
	return mux
}

func send(w http.ResponseWriter, code int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(value)
}

func refuse(w http.ResponseWriter, code int, message string) {
	send(w, code, object{"code": code, "message": message})
}

// guarded serialises requests, checks the login and injects ordered failures.
func (s *web) guarded(allowed func(*http.Request) bool, next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		s.mu.Lock()
		defer s.mu.Unlock()
		if !allowed(r) {
			refuse(w, http.StatusUnauthorized, "wrong login")
			return
		}
		if s.failure.Times > 0 && strings.Contains(r.Method+" "+r.URL.Path, s.failure.Match) {
			s.failure.Times--
			refuse(w, http.StatusInternalServerError, "simulated failure")
			return
		}
		next(w, r)
	}
}

func (s *web) auphonic(next http.HandlerFunc) http.HandlerFunc {
	return s.guarded(func(r *http.Request) bool {
		user, pwd, _ := r.BasicAuth()
		return user == auphonicUser && pwd == auphonicPwd
	}, next)
}

func (s *web) wordpress(next http.HandlerFunc) http.HandlerFunc {
	return s.guarded(func(r *http.Request) bool { return r.Header.Get("Authorization") == "Basic "+wpKey }, next)
}

func body(r *http.Request) object {
	fields := object{}
	_ = json.NewDecoder(r.Body).Decode(&fields)
	return fields
}

func readUpload(r *http.Request, field string) (*upload, error) {
	file, header, err := r.FormFile(field)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	content, err := io.ReadAll(file)
	if err != nil {
		return nil, err
	}
	sum := sha256.Sum256(content)
	return &upload{Name: path.Base(header.Filename), SHA256: hex.EncodeToString(sum[:]), Bytes: len(content), content: content}, nil
}

// --- Simulation

func (s *web) state(w http.ResponseWriter, _ *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	send(w, http.StatusOK, object{"productions": s.productions, "posts": s.posts, "media": s.media})
}

// fail makes the next requests whose "METHOD /path" contains match answer 500.
func (s *web) fail(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.failure = failure{}
	if err := json.NewDecoder(r.Body).Decode(&s.failure); err != nil {
		refuse(w, http.StatusBadRequest, err.Error())
		return
	}
	send(w, http.StatusOK, s.failure)
}

func (s *web) showMedia(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if media := s.mediaByID(r.PathValue("id")); media != nil {
		w.Header().Set("Content-Type", http.DetectContentType(media.content))
		_, _ = w.Write(media.content)
		return
	}
	http.NotFound(w, r)
}

var pageTemplate = template.Must(template.New("page").Parse(`<!doctype html><meta charset="utf-8"><title>Podflow-Simulation</title>
<style>body{font:16px system-ui;max-width:48rem;margin:2rem auto}img{max-width:20rem;display:block}article{border-top:1px solid;padding:1rem 0}</style>
<h1>Podflow-Simulation</h1>
{{range .}}<article><h2>{{.Title}}</h2><p>{{.Status}}, {{.Date}}</p>
<h3>Beitragsbild</h3><img src="/sim/media/{{.Media}}" alt=""><h3>Cover</h3><img src="{{.Poster}}" alt=""><pre>{{.Content}}</pre></article>
{{else}}<p>Noch kein Beitrag.</p>{{end}}`))

// page shows the website posts as a person would see them.
func (s *web) page(w http.ResponseWriter, _ *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	views := make([]object, 0, len(s.posts))
	for _, p := range s.posts {
		views = append(views, object{
			"Title": p.Podlove["title"], "Poster": p.Podlove["poster"], "Status": p.WordPress["status"],
			"Date": p.WordPress["date"], "Media": p.WordPress["featured_media"], "Content": p.WordPress["content"],
		})
	}
	_ = pageTemplate.Execute(w, views)
}

// --- Auphonic and YouTube

func (s *web) production(name string) *production {
	for _, p := range s.productions {
		if p.UUID == strings.TrimSuffix(name, ".json") {
			return p
		}
	}
	return nil
}

func (p *production) changed() {
	// Changing a processed production needs a new run before it can be published.
	if p.Status == statusDone {
		p.Status = statusChanged
	}
}

func (s *web) details(p *production) object {
	services := []object{}
	if p.Published > 0 {
		services = append(services, object{"type": "youtube", "result_urls": []string{"https://www.youtube.com/watch?v=sim" + p.UUID}})
	}
	return object{"data": object{
		"uuid": p.UUID, "status": p.Status, "status_string": statusNames[p.Status], "error_message": "",
		"in_review": (p.Status == statusDone || p.Status == statusChanged) && p.Published == 0, "metadata": p.Metadata,
		"output_files":      []object{{"format": "transcript", "ending": "txt", "download_url": s.base + "/sim/transcript.txt"}},
		"outgoing_services": services,
	}}
}

func (s *web) createProduction(w http.ResponseWriter, r *http.Request) {
	fields := body(r)
	if fields["preset"] == nil || fields["preset"] == "" {
		refuse(w, http.StatusBadRequest, "preset missing")
		return
	}
	metadata, _ := fields["metadata"].(object)
	p := &production{UUID: fmt.Sprintf("SIM%d", len(s.productions)+1), Metadata: metadata}
	s.productions = append(s.productions, p)
	send(w, http.StatusOK, s.details(p))
}

func (s *web) readProduction(w http.ResponseWriter, r *http.Request) {
	p := s.production(r.PathValue("file"))
	if p == nil {
		refuse(w, http.StatusNotFound, "no such production")
		return
	}
	if p.Status == statusProcessing {
		if p.polls++; p.polls >= 2 {
			p.Status = statusDone
		}
	}
	send(w, http.StatusOK, s.details(p))
}

func (s *web) changeProduction(w http.ResponseWriter, r *http.Request) {
	p := s.production(r.PathValue("file"))
	if p == nil {
		refuse(w, http.StatusNotFound, "no such production")
		return
	}
	if metadata, ok := body(r)["metadata"].(object); ok {
		p.Metadata = metadata
	}
	p.changed()
	send(w, http.StatusOK, s.details(p))
}

func (s *web) productionAction(w http.ResponseWriter, r *http.Request) {
	p := s.production(r.PathValue("uuid"))
	if p == nil {
		refuse(w, http.StatusNotFound, "no such production")
		return
	}
	switch r.PathValue("action") {
	case "upload.json":
		if image, err := readUpload(r, "image"); err == nil {
			p.Image = image
		} else if input, err := readUpload(r, "input_file"); err == nil {
			p.Input = input
		} else {
			refuse(w, http.StatusBadRequest, "no file")
			return
		}
		p.changed()
	case "start.json":
		if p.Input == nil {
			refuse(w, http.StatusBadRequest, "no input file")
			return
		}
		p.Status, p.polls = statusProcessing, 0
	case "publish.json":
		if p.Status != statusDone || p.Published > 0 {
			refuse(w, http.StatusBadRequest, "Publishing is only allowed once, when the production status is 'Done'")
			return
		}
		p.Published++
		p.PublishedImage = p.Image
	default:
		refuse(w, http.StatusNotFound, "unknown action")
		return
	}
	send(w, http.StatusOK, s.details(p))
}

// --- WordPress and Podlove

// firstPostID differs from the media ids, so mixing them up is noticed.
const firstPostID = 1000

func (s *web) post(w http.ResponseWriter, r *http.Request) *post {
	id, _ := strconv.Atoi(r.PathValue("id"))
	for _, p := range s.posts {
		if p.ID == id {
			return p
		}
	}
	refuse(w, http.StatusNotFound, "no such episode")
	return nil
}

func (s *web) mediaByID(id string) *upload {
	index, err := strconv.Atoi(id)
	if err != nil || index < 1 || index > len(s.media) {
		return nil
	}
	return s.media[index-1]
}

func merge(target, fields object) {
	for key, value := range fields {
		target[key] = value
	}
}

func (s *web) listPosts(w http.ResponseWriter, _ *http.Request) {
	send(w, http.StatusOK, []object{
		{"title": object{"rendered": "LEP#392 &#8211; Ein Gespräch mit Julia Mayer"}},
		{"title": object{"rendered": "LEP#391 &#8211; Peter &amp; Christian"}},
	})
}

func (s *web) createPost(w http.ResponseWriter, _ *http.Request) {
	p := &post{ID: firstPostID + len(s.posts), WordPress: object{"status": "draft"}, Podlove: object{}}
	s.posts = append(s.posts, p)
	send(w, http.StatusCreated, object{"id": p.ID})
}

func (s *web) readPost(w http.ResponseWriter, r *http.Request) {
	if p := s.post(w, r); p != nil {
		send(w, http.StatusOK, object{"id": p.ID, "post_id": strconv.Itoa(p.ID)})
	}
}

func (s *web) writePodlove(w http.ResponseWriter, r *http.Request) {
	if p := s.post(w, r); p != nil {
		merge(p.Podlove, body(r))
		p.Writes++
		send(w, http.StatusOK, object{})
	}
}

func (s *web) writeChapters(w http.ResponseWriter, r *http.Request) {
	if p := s.post(w, r); p != nil {
		p.Chapters = body(r)["chapters"]
		p.Writes++
		send(w, http.StatusOK, object{})
	}
}

func (s *web) writePost(w http.ResponseWriter, r *http.Request) {
	p := s.post(w, r)
	if p == nil {
		return
	}
	fields := body(r)
	if id, ok := fields["featured_media"]; ok {
		media := s.mediaByID(fmt.Sprint(id))
		if media == nil {
			refuse(w, http.StatusBadRequest, "Invalid featured media ID.")
			return
		}
		p.FeaturedImage = media
	}
	merge(p.WordPress, fields)
	p.Writes++
	send(w, http.StatusOK, object{"id": p.ID})
}

func (s *web) createMedia(w http.ResponseWriter, r *http.Request) {
	media, err := readUpload(r, "file")
	if err != nil {
		refuse(w, http.StatusBadRequest, "no file")
		return
	}
	switch filepath.Ext(media.Name) {
	case ".png", ".jpg", ".jpeg":
	default:
		refuse(w, http.StatusBadRequest, "Sorry, you are not allowed to upload this file type.")
		return
	}
	s.media = append(s.media, media)
	send(w, http.StatusCreated, object{"id": len(s.media)})
}
