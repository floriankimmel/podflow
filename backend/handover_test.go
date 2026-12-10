package main

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"path/filepath"
	"testing"
)

func getEpisode(t *testing.T, s *Server, number string) Episode {
	t.Helper()
	rec := request(t, s, http.MethodGet, "/episodes/"+number, testKey, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("get %s = %d", number, rec.Code)
	}
	var ep Episode
	if err := json.Unmarshal(rec.Body.Bytes(), &ep); err != nil {
		t.Fatal(err)
	}
	return ep
}

func TestHandoverSetAndClear(t *testing.T) {
	s := newTestServer(t)
	request(t, s, http.MethodPost, "/episodes/393/metadata", testKey, Metadata{Title: "Readiness"})

	if ep := getEpisode(t, s, "393"); ep.Handover != nil {
		t.Fatalf("handover before offer = %+v", ep.Handover)
	}

	rec := request(t, s, http.MethodPost, "/episodes/393/handover", testKey,
		Handover{Dir: "podflow-handover/393-abc", From: "geordi", Owner: "id-1"})
	if rec.Code != http.StatusOK {
		t.Fatalf("set = %d %s", rec.Code, rec.Body)
	}
	ep := getEpisode(t, s, "393")
	if ep.Handover == nil || ep.Handover.Dir != "podflow-handover/393-abc" || ep.Handover.From != "geordi" || ep.Handover.Owner != "id-1" || ep.Handover.At == "" {
		t.Fatalf("handover = %+v", ep.Handover)
	}
	if ep.Title != "Readiness" {
		t.Fatalf("title lost: %q", ep.Title)
	}

	if rec := request(t, s, http.MethodDelete, "/episodes/393/handover", testKey, nil); rec.Code != http.StatusOK {
		t.Fatalf("clear = %d", rec.Code)
	}
	if ep := getEpisode(t, s, "393"); ep.Handover != nil {
		t.Fatalf("handover after clear = %+v", ep.Handover)
	}
	if rec := request(t, s, http.MethodDelete, "/episodes/393/handover", testKey, nil); rec.Code != http.StatusOK {
		t.Fatalf("clear twice = %d", rec.Code)
	}
}

func TestHandoverNeedsDir(t *testing.T) {
	s := newTestServer(t)
	rec := request(t, s, http.MethodPost, "/episodes/393/handover", testKey, Handover{From: "geordi"})
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("no dir = %d, want 400", rec.Code)
	}
}

func TestHandoverListedAndDeletedWithEpisode(t *testing.T) {
	s := newTestServer(t)
	request(t, s, http.MethodPost, "/episodes/394/handover", testKey, Handover{Dir: "d", From: "h"})

	rec := request(t, s, http.MethodGet, "/episodes", testKey, nil)
	var list []Episode
	if err := json.Unmarshal(rec.Body.Bytes(), &list); err != nil {
		t.Fatal(err)
	}
	if len(list) != 1 || list[0].Handover == nil {
		t.Fatalf("list = %+v", list)
	}

	request(t, s, http.MethodDelete, "/episodes/394", testKey, nil)
	request(t, s, http.MethodPost, "/episodes/394/metadata", testKey, Metadata{Title: "again"})
	if ep := getEpisode(t, s, "394"); ep.Handover != nil {
		t.Fatalf("handover survived delete: %+v", ep.Handover)
	}
}

func TestHandoverOwnerColumnAddedToOldTable(t *testing.T) {
	path := filepath.Join(t.TempDir(), "old.db")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(schema + `CREATE TABLE handovers (episode_number TEXT PRIMARY KEY, dir TEXT NOT NULL,
		from_host TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL);`); err != nil {
		t.Fatal(err)
	}
	_ = db.Close()

	store, err := NewStore(path)
	if err != nil {
		t.Fatalf("migrate: %v", err)
	}
	defer store.Close()
	ep, err := store.SetHandover("1", Handover{Dir: "d", Owner: "o"})
	if err != nil || ep.Handover.Owner != "o" {
		t.Fatalf("set after migrate = %+v, %v", ep, err)
	}
}
