package main

import (
	"encoding/json"
	"fmt"
	"os"
	"time"
)

// runWatchMode streams metrics continuously as newline-delimited JSON (one full
// MetricsSnapshot per line) using a single warm Collector, so rate metrics
// (network, disk IO) stay accurate across ticks.
func runWatchMode(interval time.Duration) {
	runWatchStdout(interval)
}

// runWatchStdout emits the first snapshot immediately (so the consumer paints
// without waiting a full interval), then mirrors the TUI cadence: the first
// usable fast snapshot is followed by an immediate full snapshot, and later
// ticks wait for the configured interval after each collection finishes. Exits
// cleanly when stdout closes (parent process gone).
func runWatchStdout(interval time.Duration) {
	collector := NewCollector(processWatchOptionsFromFlags())
	enc := json.NewEncoder(os.Stdout)
	var schedule collectionSchedule

	for {
		result := collector.collectMode(schedule.nextMode(time.Now()))
		delay := schedule.recordCompletion(result, interval)
		if result.err != nil {
			fmt.Fprintf(os.Stderr, "status: collect failed: %v\n", result.err)
		}
		if err := writeWatchRecord(enc, result.data); err != nil {
			return // stdout closed; parent died, nothing left to feed.
		}
		time.Sleep(delay)
	}
}

// A timestamp records a collection attempt, including all-probe failures; do
// not publish an empty attempt as a measured zero in the NDJSON stream.
func writeWatchRecord(enc *json.Encoder, data MetricsSnapshot) error {
	if data.CollectedAt.IsZero() || !hasCoreMetrics(data) {
		return nil
	}
	return enc.Encode(data)
}
