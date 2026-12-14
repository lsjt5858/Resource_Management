package main

import (
	"bytes"
	"encoding/json"
	"os"
	"testing"
	"time"
)

func TestF099NonterminalCharacterDeviceUsesJSON(t *testing.T) {
	f, err := os.OpenFile(os.DevNull, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if !shouldUseJSONOutput(false, f) {
		t.Fatal("non-terminal character device must not enter the interactive dashboard")
	}
}

func TestF099SkipsEmptyAttemptsAndRecovers(t *testing.T) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	now := time.Now()
	s := MetricsSnapshot{CollectedAt: now}
	if err := writeWatchRecord(enc, s); err != nil || buf.Len() != 0 {
		t.Fatal("timestamp-only attempt became a record")
	}
	s.ProcessCollectedAt = &now // A verified empty process list is still evidence.
	if err := writeWatchRecord(enc, s); err != nil || !json.Valid(buf.Bytes()) || bytes.Count(buf.Bytes(), []byte{'\n'}) != 1 {
		t.Fatal("healthy record after failure did not form one NDJSON line")
	}
}
