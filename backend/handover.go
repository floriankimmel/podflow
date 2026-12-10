package main

import (
	"database/sql"
	"errors"
)

// A Handover says an episode's files wait on the podcast server's FTP for
// another host to take over the production. Dir is the episode's folder
// there: unguessable, because the FTP root is served on the web.
type Handover struct {
	Dir  string `json:"dir"`
	From string `json:"from"`
	At   string `json:"at"`
}

const handoverSchema = `
	CREATE TABLE IF NOT EXISTS handovers (
		episode_number TEXT PRIMARY KEY,
		dir TEXT NOT NULL,
		from_host TEXT NOT NULL DEFAULT '',
		created_at TEXT NOT NULL
	);
`

var errDirRequired = errors.New("dir required")

// SetHandover records a handover, replacing an earlier one, and creates the
// episode if it is unknown.
func (s *Store) SetHandover(number string, h Handover) (*Episode, error) {
	if h.Dir == "" {
		return nil, errDirRequired
	}
	ts := now()
	if err := s.upsertEpisode(Metadata{EpisodeNumber: number}, ts); err != nil {
		return nil, err
	}
	_, err := s.db.Exec(`
		INSERT INTO handovers (episode_number, dir, from_host, created_at) VALUES (?, ?, ?, ?)
		ON CONFLICT(episode_number) DO UPDATE SET
			dir = excluded.dir, from_host = excluded.from_host, created_at = excluded.created_at
	`, number, h.Dir, h.From, ts)
	if err != nil {
		return nil, err
	}
	return s.Get(number)
}

// ClearHandover removes a handover; none is no error.
func (s *Store) ClearHandover(number string) error {
	_, err := s.db.Exec(`DELETE FROM handovers WHERE episode_number = ?`, number)
	return err
}

func (s *Store) handover(number string) (*Handover, error) {
	h := &Handover{}
	err := s.db.QueryRow(
		`SELECT dir, from_host, created_at FROM handovers WHERE episode_number = ?`, number,
	).Scan(&h.Dir, &h.From, &h.At)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	return h, err
}
