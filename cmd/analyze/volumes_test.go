//go:build darwin

package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestOrdinaryOverviewExcludesVolumeRootsBeforeMeasurement(t *testing.T) {
	root := t.TempDir()
	local := filepath.Join(root, "VolumesBackup", "local")
	if err := os.MkdirAll(local, 0o700); err != nil {
		t.Fatal(err)
	}
	alias := filepath.Join(root, "ExternalAlias")
	if err := os.Symlink("/Volumes", alias); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", alias)
	entries := createOverviewEntriesWithInsights([]dirEntry{
		{Path: "/Volumes"}, {Path: "/Volumes/External/project"}, {Path: local}, {Path: alias},
		{Path: "/System/Volumes/Data/Volumes/External/project"},
	})
	if discovered := createInsightEntries(); len(discovered) != 0 {
		t.Fatalf("external alias HOME returned insights: %v", discovered)
	}
	seen := map[string]bool{}
	for _, entry := range entries {
		seen[entry.Path] = true
	}
	if seen["/Volumes"] || seen["/Volumes/External/project"] || seen["/System/Volumes/Data/Volumes/External/project"] || seen[alias] || !seen[local] {
		t.Fatalf("unexpected ordinary overview paths: %v", seen)
	}
	for _, path := range []string{"/Volumes", "/Volumes/External"} {
		resolved, isOverview, err := resolveScanTarget("", []string{path})
		if err != nil || isOverview || resolved != path {
			t.Fatalf("explicit target %q: path=%q overview=%v err=%v", path, resolved, isOverview, err)
		}
	}
}
