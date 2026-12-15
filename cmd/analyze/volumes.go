//go:build darwin

package main

import (
	"path/filepath"
	"slices"
	"strings"
)

// Default overview rows are background measurement jobs. Exclude mount roots
// before they are dispatched, including an insight or HOME located on a volume.
// Explicit scans of /Volumes (or a directory on a disk) do not use this filter.
func ordinaryOverviewEntries(entries []dirEntry) []dirEntry {
	return slices.DeleteFunc(entries, func(entry dirEntry) bool {
		path := filepath.Clean(entry.Path)
		return path == "/Volumes" || strings.HasPrefix(path, "/Volumes/")
	})
}
