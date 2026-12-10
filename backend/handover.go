package main

import (
	"database/sql"
	"errors"
)

// A Handover is the copy of an episode's files on the podcast server's FTP,
// kept current by the app that owns the production, so the other host can
// take it over. Dir is the episode's folder there: unguessable, because the
// FTP root is served on the web. Owner identifies the owning app install,
// From names its Mac for people; At is the last sync.
type Handover struct {
	Dir   string `json:"dir"`
	From  string `json:"from"`
	Owner string `json:"owner"`
	At    string `json:"at"`
}

const handoverSchema = `
	CREATE TABLE IF NOT EXISTS handovers (
		episode_number TEXT PRIMARY KEY,
		dir TEXT NOT NULL,
		from_host TEXT NOT NULL DEFAULT '',
		owner TEXT NOT NULL DEFAULT '',
		created_at TEXT NOT NULL
	);
`

// migrateHandovers adds the owner column to a handovers table created
// before it existed.
func (s *Store) migrateHandovers() error {
	has, err := s.hasColumn("handovers", "owner")
	if err != nil || has {
		return err
	}
	_, err = s.db.Exec(`ALTER TABLE handovers ADD COLUMN owner TEXT NOT NULL DEFAULT ''`)
	return err
}

var errDirRequired = errors.New("dir required")

// SetHandover records the episode's copy, replacing an earlier record, and
// creates the episode if it is unknown.
func (s *Store) SetHandover(number string, h Handover) (*Episode, error) {
	if h.Dir == "" {
		return nil, errDirRequired
	}
	ts := now()
	if err := s.upsertEpisode(Metadata{EpisodeNumber: number}, ts); err != nil {
		return nil, err
	}
	_, err := s.db.Exec(`
		INSERT INTO handovers (episode_number, dir, from_host, owner, created_at) VALUES (?, ?, ?, ?, ?)
		ON CONFLICT(episode_number) DO UPDATE SET
			dir = excluded.dir, from_host = excluded.from_host, owner = excluded.owner,
			created_at = excluded.created_at
	`, number, h.Dir, h.From, h.Owner, ts)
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
		`SELECT dir, from_host, owner, created_at FROM handovers WHERE episode_number = ?`, number,
	).Scan(&h.Dir, &h.From, &h.Owner, &h.At)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	return h, err
}
