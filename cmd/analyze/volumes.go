//go:build darwin

package main

import (
	"path/filepath"
	"slices"
	"strings"
)

// Default overview rows are background measurement jobs. Exclude mount roots
// before they are discovered or dispatched, including an insight or HOME located
// on a volume. Explicit path scans do not use this filter.
func ordinaryOverviewEntries(entries []dirEntry) []dirEntry {
	return slices.DeleteFunc(entries, func(entry dirEntry) bool { return !ordinaryOverviewPath(entry.Path) })
}

func isVolumeOverviewPath(path string) bool {
	// Finder's volume namespace is also reachable through the APFS Data root.
	const dataVolume = "/System/Volumes/Data/Volumes"
	return path == "/Volumes" || strings.HasPrefix(path, "/Volumes/") ||
		path == dataVolume || strings.HasPrefix(path, dataVolume+"/")
}

func ordinaryOverviewPath(path string) bool {
	path = filepath.Clean(path)
	if !filepath.IsAbs(path) || isVolumeOverviewPath(path) {
		return false
	}
	// Resolve aliases before any directory enumeration or measurement. An
	// unresolved candidate is not a known local path and is not measured.
	resolved, err := filepath.EvalSymlinks(path)
	return err == nil && !isVolumeOverviewPath(resolved)
}
