package domainroute

import (
	"encoding/json"
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"time"
)

type snapshotPair struct {
	Client, Dest netip.Addr
	Name         string
	Expiry       int64
}

type snapshotFile struct {
	Version int
	Entries []snapshotPair
}

func (c *Cache) Save(path string) error {
	return c.snapshot().save(path)
}

func (c *Cache) snapshot() snapshotFile {
	s := snapshotFile{Version: 1}
	if c.justifications != 0 {
		s.Entries = make([]snapshotPair, 0, c.justifications)
	}
	for k, entry := range c.pairs {
		for name, exp := range entry.names {
			s.Entries = append(s.Entries, snapshotPair{k.client, k.dest, name, exp.Unix()})
		}
	}
	return s
}

func (s snapshotFile) save(path string) error {
	b, err := json.Marshal(s)
	if err != nil {
		return err
	}
	if len(b) > 2<<20 {
		return errors.New("domain snapshot too large")
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".pairs-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err := f.Chmod(0600); err != nil {
		f.Close()
		return err
	}
	if _, err := f.Write(b); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}

func (c *Cache) Load(path string, now time.Time) error {
	b, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if len(b) > 2<<20 {
		return errors.New("domain snapshot too large")
	}
	// Декодируем адреса строками, чтобы пропускать отдельные некорректные записи.
	var s struct {
		Version int
		Entries []struct {
			Client, Dest, Name string
			Expiry             int64
		}
	}
	if err := json.Unmarshal(b, &s); err != nil {
		return err
	}
	if s.Version != 1 || len(s.Entries) > maxJustifications {
		return errors.New("invalid domain snapshot")
	}
	c.resetPairs()
	for _, e := range s.Entries {
		client, ce := netip.ParseAddr(e.Client)
		dest, de := netip.ParseAddr(e.Dest)
		if ce != nil || de != nil || !EligibleDestination(dest) || !c.rules.Match(e.Name) || e.Expiry <= now.Unix() {
			continue
		}
		if c.global {
			if client != networkWide {
				continue
			}
		} else if _, err := clientSet(client); err != nil {
			continue
		}
		c.learn(pair{client, dest}, e.Name, time.Unix(e.Expiry, 0))
	}
	return nil
}
