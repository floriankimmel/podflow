package main

import (
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// Event is one entry of the desktop app's remote log: app start, run start/end/failure,
// errors and crash reports, so failures on another host can be read from here.
type Event struct {
	ID         int64  `json:"id"`
	Time       string `json:"time"`
	Host       string `json:"host"`
	User       string `json:"user,omitempty"`
	AppVersion string `json:"appVersion,omitempty"`
	Episode    string `json:"episode,omitempty"`
	Kind       string `json:"kind"`
	Level      string `json:"level"`
	Message    string `json:"message"`
	Detail     string `json:"detail,omitempty"`
}

const (
	eventRetention   = 90 * 24 * time.Hour
	maxEventDetail   = 64 * 1024
	maxEventMessage  = 2 * 1024
	defaultEventList = 100
	maxEventList     = 1000
)

var validLevels = map[string]bool{"info": true, "warning": true, "error": true}

const eventsSchema = `
	CREATE TABLE IF NOT EXISTS events (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		time TEXT NOT NULL,
		host TEXT NOT NULL DEFAULT '',
		user TEXT NOT NULL DEFAULT '',
		app_version TEXT NOT NULL DEFAULT '',
		episode TEXT NOT NULL DEFAULT '',
		kind TEXT NOT NULL,
		level TEXT NOT NULL,
		message TEXT NOT NULL DEFAULT '',
		detail TEXT NOT NULL DEFAULT ''
	);
	CREATE INDEX IF NOT EXISTS events_time ON events(time);
`

func errRequired(what string) error { return errors.New(what + " required") }

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "\n… (gekürzt)"
}

// AddEvent stores an event with the server's time and drops events older than the retention.
// A client-sent time (e.g. for events queued while offline) is kept when it parses.
func (s *Store) AddEvent(e Event) (Event, error) {
	if e.Kind == "" {
		return Event{}, errRequired("kind")
	}
	if e.Level == "" {
		e.Level = "info"
	}
	if !validLevels[e.Level] {
		return Event{}, errRequired("level info|warning|error")
	}
	now := time.Now().UTC()
	if t, err := time.Parse(time.RFC3339, e.Time); err == nil && t.Before(now.Add(time.Minute)) {
		e.Time = t.UTC().Format(time.RFC3339)
	} else {
		e.Time = now.Format(time.RFC3339)
	}
	e.Message = truncate(e.Message, maxEventMessage)
	e.Detail = truncate(e.Detail, maxEventDetail)
	res, err := s.db.Exec(
		`INSERT INTO events (time, host, user, app_version, episode, kind, level, message, detail)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		e.Time, e.Host, e.User, e.AppVersion, e.Episode, e.Kind, e.Level, e.Message, e.Detail)
	if err != nil {
		return Event{}, err
	}
	e.ID, _ = res.LastInsertId()
	_, err = s.db.Exec(`DELETE FROM events WHERE time < ?`, now.Add(-eventRetention).Format(time.RFC3339))
	return e, err
}

type EventFilter struct {
	Limit   int
	Level   string // minimum level: "warning" returns warnings and errors
	Episode string
	Host    string
}

// ListEvents returns the newest events first.
func (s *Store) ListEvents(f EventFilter) ([]Event, error) {
	query := `SELECT id, time, host, user, app_version, episode, kind, level, message, detail FROM events WHERE 1=1`
	var args []any
	switch f.Level {
	case "warning":
		query += ` AND level IN ('warning', 'error')`
	case "error":
		query += ` AND level = 'error'`
	}
	if f.Episode != "" {
		query += ` AND episode = ?`
		args = append(args, f.Episode)
	}
	if f.Host != "" {
		query += ` AND host = ?`
		args = append(args, f.Host)
	}
	query += ` ORDER BY id DESC LIMIT ?`
	args = append(args, f.Limit)
	rows, err := s.db.Query(query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	events := []Event{}
	for rows.Next() {
		var e Event
		if err := rows.Scan(&e.ID, &e.Time, &e.Host, &e.User, &e.AppVersion, &e.Episode,
			&e.Kind, &e.Level, &e.Message, &e.Detail); err != nil {
			return nil, err
		}
		events = append(events, e)
	}
	return events, rows.Err()
}

// Routes:
//
//	POST /events   store one event
//	GET  /events   newest first; ?limit=100&level=warning|error&episode=371&host=…
func (s *Server) handleEvents(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodPost:
		var e Event
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 256*1024)).Decode(&e); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{errorKey: errInvalidJSON})
			return
		}
		stored, err := s.store.AddEvent(e)
		if err != nil {
			if strings.Contains(err.Error(), "required") {
				writeJSON(w, http.StatusBadRequest, map[string]string{errorKey: err.Error()})
				return
			}
			serverError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, stored)
	case http.MethodGet:
		q := r.URL.Query()
		limit, err := strconv.Atoi(q.Get("limit"))
		if err != nil || limit <= 0 {
			limit = defaultEventList
		}
		if limit > maxEventList {
			limit = maxEventList
		}
		events, err := s.store.ListEvents(EventFilter{
			Limit: limit, Level: q.Get("level"), Episode: q.Get("episode"), Host: q.Get("host"),
		})
		if err != nil {
			serverError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, events)
	default:
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{errorKey: "method not allowed"})
	}
}
