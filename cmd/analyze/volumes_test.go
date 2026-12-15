//go:build darwin

package main

import "testing"

func TestOrdinaryOverviewExcludesVolumeRootsBeforeMeasurement(t *testing.T) {
	t.Setenv("HOME", "/Volumes/External/home")
	entries := createOverviewEntriesWithInsights([]dirEntry{
		{Path: "/Volumes"}, {Path: "/Volumes/External/project"}, {Path: "/VolumesBackup/local"},
	})
	seen := map[string]bool{}
	for _, entry := range entries {
		seen[entry.Path] = true
	}
	if seen["/Volumes"] || seen["/Volumes/External/home"] || seen["/Volumes/External/project"] || !seen["/VolumesBackup/local"] || !seen["/Applications"] {
		t.Fatalf("unexpected ordinary overview paths: %v", seen)
	}
	for _, path := range []string{"/Volumes", "/Volumes/External"} {
		resolved, isOverview, err := resolveScanTarget("", []string{path})
		if err != nil || isOverview || resolved != path {
			t.Fatalf("explicit target %q: path=%q overview=%v err=%v", path, resolved, isOverview, err)
		}
	}
}
