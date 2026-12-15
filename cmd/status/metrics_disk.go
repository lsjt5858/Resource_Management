package main

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/shirou/gopsutil/v4/disk"
)

var skipDiskMounts = map[string]bool{
	"/System/Volumes/VM":       true,
	"/System/Volumes/Preboot":  true,
	"/System/Volumes/Update":   true,
	"/System/Volumes/xarts":    true,
	"/System/Volumes/Hardware": true,
	"/System/Volumes/Data":     true,
	"/dev":                     true,
}

var skipDiskFSTypes = map[string]bool{
	"afpfs":   true,
	"autofs":  true,
	"cifs":    true,
	"devfs":   true,
	"fuse":    true,
	"fuseblk": true,
	"fusefs":  true,
	"macfuse": true,
	"nfs":     true,
	"osxfuse": true,
	"procfs":  true,
	"smbfs":   true,
	"tmpfs":   true,
	"webdav":  true,
}

var (
	diskPartitionsFunc = disk.Partitions
	diskUsageFunc      = disk.Usage
)

const (
	smartStatusVerified    = "verified"
	smartStatusFailing     = "failing"
	smartStatusUnsupported = "unsupported"
	smartStatusUnknown     = "unknown"
)

func collectDisks() ([]DiskStatus, error) {
	return collectDisksWithCorrections(true)
}

func collectDisksFast() ([]DiskStatus, error) {
	return collectDisksWithCorrections(false)
}

func collectDisksWithCorrections(useCorrections bool) ([]DiskStatus, error) {
	partitions, err := diskPartitionsFunc(false)
	if err != nil {
		return nil, err
	}

	var (
		disks      []DiskStatus
		probes     []*diskPlistProbe
		seenDevice = make(map[string]bool)
	)
	for _, part := range partitions {
		if shouldSkipDiskPartition(part) {
			continue
		}
		// APFS volumes and snapshots in one container share a diskN base.
		// Capacity is not an identity: independent disks can be equally sized.
		baseDevice := baseDeviceName(part.Device)
		if baseDevice == "" {
			baseDevice = part.Device
		}
		if seenDevice[baseDevice] {
			continue
		}
		usage, err := diskUsageFunc(part.Mountpoint)
		if err != nil || usage.Total == 0 {
			continue
		}
		total := usage.Total
		var plistProbe *diskPlistProbe
		if useCorrections && runtime.GOOS == "darwin" {
			// The total-size correction and the APFS container-free correction
			// both read the same `diskutil info -plist` document, so one bounded
			// probe per mount serves both instead of spawning diskutil twice.
			plistProbe = newDiskPlistProbe(part.Mountpoint)
			total = correctDiskTotalBytesWithProbe(total, plistProbe)
		}
		// Skip <1GB volumes.
		if total < 1<<30 {
			continue
		}
		rawUsed, usedPercent := rawDiskUsage(runtime.GOOS, usage)
		used := rawUsed
		purgeable := uint64(0)
		freeBytes := uint64(0)
		availableBytes := uint64(0)
		availableOK := false
		if usage.Free <= usage.Total {
			freeBytes = usage.Free
		}
		if useCorrections && runtime.GOOS == "darwin" && strings.ToLower(part.Fstype) == "apfs" {
			used, usedPercent, purgeable, availableBytes, availableOK = correctAPFSDiskUsageWithProbe(
				part.Mountpoint, total, rawUsed, usage.Free, plistProbe)
		}

		var available *uint64
		if availableOK && availableBytes <= total {
			available = &availableBytes
		}

		disks = append(disks, DiskStatus{
			Mount:       part.Mountpoint,
			Device:      part.Device,
			Used:        used,
			Total:       total,
			UsedPercent: usedPercent,
			Fstype:      part.Fstype,
			External:    !useCorrections && strings.HasPrefix(part.Mountpoint, "/Volumes/"),
			SmartStatus: smartStatusUnknown,
			Free:        freeBytes,
			Available:   available,
			Purgeable:   purgeable,
		})
		probes = append(probes, plistProbe)
		seenDevice[baseDevice] = true
	}

	if useCorrections {
		annotateDiskMetadataWithProbes(disks, probes)
	}

	sort.Slice(disks, func(i, j int) bool {
		// First, prefer internal disks over external
		if disks[i].External != disks[j].External {
			return !disks[i].External
		}
		// Then sort by size (largest first)
		return disks[i].Total > disks[j].Total
	})

	if len(disks) > 3 {
		disks = disks[:3]
	}

	return disks, nil
}

func shouldSkipDiskPartition(part disk.PartitionStat) bool {
	if strings.HasPrefix(part.Device, "/dev/loop") {
		return true
	}
	if skipDiskMounts[part.Mountpoint] {
		return true
	}
	if strings.HasPrefix(part.Mountpoint, "/System/Volumes/") {
		return true
	}
	if strings.HasPrefix(part.Mountpoint, "/private/") {
		return true
	}
	// Read-only hidden mounts are sealed images, not disks the user manages:
	// Xcode mounts each iOS simulator runtime that way under
	// /Library/Developer/CoreSimulator/Volumes, which otherwise showed as an
	// almost full EXTR disk. Both flags are required because Time Machine
	// mounts its writable backup disks nobrowse, and those must stay visible.
	if slices.Contains(part.Opts, "nobrowse") && slices.Contains(part.Opts, "ro") {
		return true
	}

	fstype := strings.ToLower(part.Fstype)
	if skipDiskFSTypes[fstype] || strings.Contains(fstype, "fuse") {
		return true
	}

	// On macOS, local disks should come from /dev. This filters sshfs/macFUSE-style
	// mounts that can mirror the root volume and show up as duplicate internal disks.
	if runtime.GOOS == "darwin" && part.Device != "" && !strings.HasPrefix(part.Device, "/dev/") {
		return true
	}

	return false
}

type diskMetadata struct {
	External    bool
	SmartStatus string
}

var (
	// Slow disk metadata cache.
	lastDiskCacheAt   time.Time
	diskMetadataCache = make(map[string]diskMetadata)
	diskCacheTTL      = 2 * time.Minute

	// Finder startup disk usage cache (macOS APFS purgeable-aware).
	finderDiskCacheMu  sync.Mutex
	finderDiskCachedAt time.Time
	finderDiskFree     uint64
	finderDiskTotal    uint64

	// Trash size cache. ~/.Trash can contain deep trees, and status refreshes
	// every second; a short cache prevents repeated WalkDir work without
	// hiding changes for long.
	trashSizeCacheMu      sync.Mutex
	trashSizeCachedAt     time.Time
	trashSizeCachedValue  uint64
	trashSizeCachedApprox bool
	trashSizeCacheTTL     = 5 * time.Second
)

func annotateDiskMetadata(disks []DiskStatus) {
	annotateDiskMetadataWithProbes(disks, nil)
}

// annotateDiskMetadataWithProbes fills External and SmartStatus. probes, when
// given, is parallel to disks and holds the `diskutil info -plist` read the
// collection pass already made for that volume; its Internal and SMARTStatus
// keys answer without a second diskutil call. A volume whose plist lacks
// either key keeps the text `diskutil info <disk>` read and its fallbacks.
func annotateDiskMetadataWithProbes(disks []DiskStatus, probes []*diskPlistProbe) {
	if len(disks) == 0 || runtime.GOOS != "darwin" || !commandExists("diskutil") {
		return
	}

	now := time.Now()
	// Clear stale cache.
	if now.Sub(lastDiskCacheAt) > diskCacheTTL {
		diskMetadataCache = make(map[string]diskMetadata)
		lastDiskCacheAt = now
	}

	for i := range disks {
		base := baseDeviceName(disks[i].Device)
		if base == "" {
			base = disks[i].Device
		}

		if metadata, ok := diskMetadataCache[base]; ok {
			disks[i].External = metadata.External
			disks[i].SmartStatus = metadata.SmartStatus
			continue
		}

		var probe *diskPlistProbe
		if i < len(probes) {
			probe = probes[i]
		}
		metadata, ok := diskMetadataFromPlistProbe(probe)
		var err error
		if !ok {
			metadata, err = readDiskMetadata(base)
		}
		if err != nil {
			metadata.External = strings.HasPrefix(disks[i].Mount, "/Volumes/")
		}
		disks[i].External = metadata.External
		disks[i].SmartStatus = metadata.SmartStatus
		diskMetadataCache[base] = metadata
	}
}

func baseDeviceName(device string) string {
	device = strings.TrimPrefix(device, "/dev/")
	if !strings.HasPrefix(device, "disk") {
		return device
	}
	for i := 4; i < len(device); i++ {
		if device[i] == 's' {
			return device[:i]
		}
	}
	return device
}

func readDiskMetadata(device string) (diskMetadata, error) {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()

	out, err := runCmd(ctx, "diskutil", "info", device)
	if err != nil {
		return diskMetadata{SmartStatus: smartStatusUnknown}, err
	}
	return parseDiskMetadata(out)
}

func parseDiskMetadata(out string) (diskMetadata, error) {
	metadata := diskMetadata{SmartStatus: smartStatusUnknown}
	var (
		externalFound bool
		locationFound bool
		locationValue bool
	)
	for line := range strings.Lines(out) {
		trim := strings.TrimSpace(line)
		if strings.HasPrefix(trim, "Internal:") {
			externalFound = true
			metadata.External = strings.Contains(trim, "No")
		}
		if !externalFound && strings.HasPrefix(trim, "Device Location:") {
			locationFound = true
			locationValue = strings.Contains(trim, "External")
		}
		if smartValue, ok := strings.CutPrefix(trim, "SMART Status:"); ok {
			metadata.SmartStatus = normalizeSmartStatus(smartValue)
		}
	}
	if !externalFound && locationFound {
		externalFound = true
		metadata.External = locationValue
	}
	if !externalFound {
		return metadata, errors.New("diskutil info missing Internal field")
	}
	return metadata, nil
}

func normalizeSmartStatus(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "verified":
		return smartStatusVerified
	case "failing", "failed":
		return smartStatusFailing
	case "not supported", "unsupported":
		return smartStatusUnsupported
	default:
		return smartStatusUnknown
	}
}

// diskMetadataFromPlistProbe reads External and SmartStatus from the plist
// probe. ok is false when there is no probe, it failed, or either key is
// absent (some external disks and disk images omit SMARTStatus).
func diskMetadataFromPlistProbe(probe *diskPlistProbe) (diskMetadata, bool) {
	if probe == nil {
		return diskMetadata{}, false
	}
	out, err := probe.output()
	if err != nil {
		return diskMetadata{}, false
	}
	internal, ok := extractPlistBool(out, "Internal")
	if !ok {
		return diskMetadata{}, false
	}
	smart, ok := extractPlistString(out, "SMARTStatus")
	if !ok {
		return diskMetadata{}, false
	}
	return diskMetadata{External: !internal, SmartStatus: normalizeSmartStatus(smart)}, true
}

// diskPlistProbe memoizes one bounded `diskutil info -plist <mount>` read for
// a single collection pass. The total-size correction and the APFS
// container-free correction ask about the same mountpoint and the plist
// already carries both values, so sharing the probe removes one diskutil
// subprocess per volume without changing either fallback chain.
type diskPlistProbe struct {
	mountpoint string
	once       sync.Once
	raw        string
	err        error
}

func newDiskPlistProbe(mountpoint string) *diskPlistProbe {
	return &diskPlistProbe{mountpoint: mountpoint}
}

// output runs the probe at most once; concurrent callers are not expected (the
// collection loop is serial) but sync.Once keeps it safe and idempotent.
func (p *diskPlistProbe) output() (string, error) {
	p.once.Do(func() {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		p.raw, p.err = runCmd(ctx, "diskutil", "info", "-plist", p.mountpoint)
	})
	return p.raw, p.err
}

func (p *diskPlistProbe) totalBytes() (uint64, error) {
	out, err := p.output()
	if err != nil {
		return 0, err
	}
	// Prefer TotalSize, but keep older/plainer keys as fallbacks.
	return extractPlistUint(out, "TotalSize", "DiskSize", "Size")
}

func (p *diskPlistProbe) containerFreeBytes() (uint64, error) {
	out, err := p.output()
	if err != nil {
		return 0, err
	}
	return extractPlistUint(out, "APFSContainerFree")
}

// rawDiskUsage returns the statfs-based used bytes and percent before any APFS
// correction. On darwin, gopsutil v4.26.11+ fills UsageStat.Used from
// ATTR_VOL_SPACEUSED, the space this one APFS volume uses: about 14 GB for the
// sealed system volume at "/" while the container holds hundreds of GB. Use
// Total-Free instead, which is (Blocks-Bavail)*Bsize; APFS reports Bfree equal
// to Bavail, so this equals the (Blocks-Bfree)*Bsize figure gopsutil returned
// before. Other platforms keep gopsutil's values, where Used still excludes
// the filesystem reserve.
func rawDiskUsage(goos string, usage *disk.UsageStat) (used uint64, usedPercent float64) {
	if goos != "darwin" {
		return usage.Used, usage.UsedPercent
	}
	if usage.Total == 0 || usage.Free >= usage.Total {
		return 0, 0
	}
	used = usage.Total - usage.Free
	return used, float64(used) / float64(usage.Total) * 100.0
}

// correctDiskTotalBytesWithProbe uses diskutil's plist output when macOS
// reports a meaningfully different disk size than gopsutil. This fixes
// external APFS volumes that can show doubled capacities through
// statfs/gopsutil.
func correctDiskTotalBytesWithProbe(rawTotal uint64, probe *diskPlistProbe) uint64 {
	if rawTotal == 0 || !commandExists("diskutil") {
		return rawTotal
	}

	diskutilTotal, err := probe.totalBytes()
	if err != nil || diskutilTotal == 0 {
		return rawTotal
	}

	if uint64AbsDiff(rawTotal, diskutilTotal) > 1<<30 {
		return diskutilTotal
	}

	return rawTotal
}

// correctAPFSDiskUsageWithProbe returns corrected used bytes, percent, the
// purgeable bytes Finder counts as free, and an independent available figure.
// Only Tier 1 (Finder free) is promoted to Available; Tier 2's
// APFSContainerFree corrects snapshot space in the used figure but is a
// container-level reading, not a Finder-grade available value, so it is not
// published as Available (availableOK=false). The raw fallback likewise
// reports availableOK=false. Available is never estimated as total-used.
// Three-tier fallback:
//  1. Finder via osascript (startup disk only)
//  2. diskutil APFSContainerFree, corrects APFS snapshot space in used only
//  3. Raw gopsutil values, original statfs-based calculation
func correctAPFSDiskUsageWithProbe(mountpoint string, total, rawUsed, rawFree uint64, probe *diskPlistProbe) (used uint64, usedPercent float64, purgeable uint64, available uint64, availableOK bool) {
	// Tier 1: Finder via osascript (startup disk at "/" only).
	if mountpoint == "/" && commandExists("osascript") {
		if finderFree, finderTotal, err := getFinderStartupDiskFreeBytes(); err == nil &&
			finderTotal > 0 && finderFree <= finderTotal {
			used = finderTotal - finderFree
			usedPercent = float64(used) / float64(finderTotal) * 100.0
			return used, usedPercent, finderPurgeableBytes(rawFree, finderFree), finderFree, true
		}
	}

	// Tier 2: diskutil APFSContainerFree (corrects APFS local snapshots in the
	// used figure). Container free is not promoted to Available: it is not a
	// Finder reading and must not be presented as Finder available space.
	if commandExists("diskutil") {
		if containerFree, err := probe.containerFreeBytes(); err == nil && containerFree <= total {
			corrected := total - containerFree
			// Only apply if it meaningfully differs (>1GB) from raw to avoid noise.
			if rawUsed > corrected && rawUsed-corrected > 1<<30 {
				used = corrected
				usedPercent = float64(used) / float64(total) * 100.0
				return used, usedPercent, 0, 0, false
			}
		}
	}

	// Tier 3: fall back to raw gopsutil values.
	return rawUsed, float64(rawUsed) / float64(total) * 100.0, 0, 0, false
}

// finderPurgeableBytes returns the purgeable portion of Finder's free space:
// Finder counts reclaimable purgeable files as free, while statfs (df) does
// not, so the difference is the purgeable total. Both inputs must come from
// the same accounting: rawFree is the statfs free figure, never a value
// derived from the diskutil-corrected total, or the correction itself would
// be misreported as purgeable space.
func finderPurgeableBytes(rawFree, finderFree uint64) uint64 {
	if finderFree <= rawFree {
		return 0
	}
	return finderFree - rawFree
}

// authPromptsDisabled mirrors the shell test-mode guard: MOLE_TEST_MODE or
// MOLE_TEST_NO_AUTH set to 1 means nothing may raise an authorization prompt.
func authPromptsDisabled() bool {
	return os.Getenv("MOLE_TEST_MODE") == "1" || os.Getenv("MOLE_TEST_NO_AUTH") == "1"
}

// getFinderStartupDiskFreeBytes queries Finder via osascript for the startup
// disk free space. Finder's value includes purgeable caches and APFS snapshots,
// matching the "X GB of Y GB used" display. Results are cached for 2 minutes.
func getFinderStartupDiskFreeBytes() (free, total uint64, err error) {
	// An Apple event to Finder can raise a TCC Automation prompt, so test and
	// no-auth runs fall through to the diskutil and statfs tiers instead.
	if authPromptsDisabled() {
		return 0, 0, errors.New("finder query disabled in test mode")
	}

	finderDiskCacheMu.Lock()
	defer finderDiskCacheMu.Unlock()

	if !finderDiskCachedAt.IsZero() && time.Since(finderDiskCachedAt) < diskCacheTTL {
		return finderDiskFree, finderDiskTotal, nil
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	// Single call returns both values as a comma-separated pair.
	out, err := runCmd(ctx, "osascript", "-e",
		`tell application "Finder" to return {free space of startup disk, capacity of startup disk}`)
	if err != nil {
		// Cache the failure timestamp so repeated calls within diskCacheTTL
		// return immediately instead of each waiting the full 5s timeout.
		finderDiskCachedAt = time.Now()
		return 0, 0, err
	}

	// Output format: "3.2489E+11, 4.9438E+11" or "324892202048, 494384795648"
	parts := strings.SplitN(strings.TrimSpace(out), ",", 2)
	if len(parts) != 2 {
		return 0, 0, fmt.Errorf("unexpected osascript output: %q", out)
	}

	freeF, err1 := strconv.ParseFloat(strings.TrimSpace(parts[0]), 64)
	totalF, err2 := strconv.ParseFloat(strings.TrimSpace(parts[1]), 64)
	if err1 != nil || err2 != nil || freeF <= 0 || totalF <= 0 {
		return 0, 0, fmt.Errorf("failed to parse osascript output: %q", out)
	}

	finderDiskFree = uint64(freeF)
	finderDiskTotal = uint64(totalF)
	finderDiskCachedAt = time.Now()
	return finderDiskFree, finderDiskTotal, nil
}

func extractPlistUint(plist string, keys ...string) (uint64, error) {
	for _, key := range keys {
		marker := "<key>" + key + "</key>"
		_, rest, found := strings.Cut(plist, marker)
		if !found {
			continue
		}

		_, rest, found = strings.Cut(rest, "<integer>")
		if !found {
			continue
		}

		value, _, found := strings.Cut(rest, "</integer>")
		if !found {
			continue
		}

		parsed, err := strconv.ParseUint(strings.TrimSpace(value), 10, 64)
		if err != nil {
			return 0, fmt.Errorf("failed to parse %s: %v", key, err)
		}
		return parsed, nil
	}

	return 0, fmt.Errorf("%s not found", strings.Join(keys, "/"))
}

// extractPlistBool reads the <true/> or <false/> that follows <key>key</key>.
func extractPlistBool(plist, key string) (bool, bool) {
	_, rest, found := strings.Cut(plist, "<key>"+key+"</key>")
	if !found {
		return false, false
	}
	rest = strings.TrimSpace(rest)
	switch {
	case strings.HasPrefix(rest, "<true/>"):
		return true, true
	case strings.HasPrefix(rest, "<false/>"):
		return false, true
	}
	return false, false
}

// extractPlistString reads the <string> value that follows <key>key</key>.
func extractPlistString(plist, key string) (string, bool) {
	_, rest, found := strings.Cut(plist, "<key>"+key+"</key>")
	if !found {
		return "", false
	}
	rest, found = strings.CutPrefix(strings.TrimSpace(rest), "<string>")
	if !found {
		return "", false
	}
	value, _, found := strings.Cut(rest, "</string>")
	if !found {
		return "", false
	}
	return value, true
}

func uint64AbsDiff(a, b uint64) uint64 {
	if a > b {
		return a - b
	}
	return b - a
}

func (c *Collector) collectDiskIO(now time.Time) DiskIOStatus {
	// gopsutil aggregates by BSD name and can coerce missing counters to
	// zero. Keep that separate from the checked registry observation.
	counters, err := disk.IOCounters()
	result := c.recordDiskIO(now, counters, err)
	result.sample = c.collectDiskIOSample()
	return result
}

// statusJSONDiskPairInterval is the gap between the baseline observation and
// the snapshot observation for the single-process --json disk-IO delta.
const statusJSONDiskPairInterval = 250 * time.Millisecond

// warmupDiskIO records a baseline disk-IO sample without publishing rates.
// The second observation inside the same process then computes a real
// driver delta; watch mode keeps its existing per-frame warmup behaviour.
func (c *Collector) warmupDiskIO() {
	_ = c.collectDiskIO(time.Now())
}

func (c *Collector) recordDiskIO(now time.Time, counters map[string]disk.IOCountersStat, err error) DiskIOStatus {
	var result DiskIOStatus
	// Keep the published rates, clock, and baseline rules for existing callers.
	if err != nil || len(counters) == 0 {
		return result
	}

	var total disk.IOCountersStat
	for _, v := range counters {
		total.ReadBytes += v.ReadBytes
		total.WriteBytes += v.WriteBytes
	}

	if c.lastDiskAt.IsZero() {
		c.prevDiskIO = total
		c.lastDiskAt = now
		return result
	}

	elapsed := now.Sub(c.lastDiskAt).Seconds()
	if elapsed <= 0 {
		elapsed = 1
	}

	readRate := float64(counterDelta(total.ReadBytes, c.prevDiskIO.ReadBytes)) / 1024 / 1024 / elapsed
	writeRate := float64(counterDelta(total.WriteBytes, c.prevDiskIO.WriteBytes)) / 1024 / 1024 / elapsed

	c.prevDiskIO = total
	c.lastDiskAt = now

	if readRate < 0 {
		readRate = 0
	}
	if writeRate < 0 {
		writeRate = 0
	}

	result.ReadRate, result.WriteRate = readRate, writeRate
	return result
}

type diskIOSampleState uint8

const (
	diskIOWarmup diskIOSampleState = iota + 1
	diskIOReady
	diskIOMissing
	diskIOFailed
	diskIODevicesChanged
	diskIOCountersReset
	diskIOInvalidInterval
)

const diskIOSourceIOKit = "iokit"

var errDarwinDiskIOStatsMissing = errors.New("missing IOKit disk statistics")

type diskIOSample struct {
	state     diskIOSampleState
	source    string
	sampledAt time.Time
	interval  time.Duration
	readRate  float64
	writeRate float64
}

// A counter pair is recorded only after both properties have been validated.
type diskIOCounter struct {
	readBytes  uint64
	writeBytes uint64
}

type diskIOSampler struct {
	previous map[uint64]diskIOCounter // Registry IDs of the statistics owners.
	lastAt   time.Time
}

func (s *diskIOSampler) observe(at time.Time, counters map[uint64]diskIOCounter, err error) diskIOSample {
	result := diskIOSample{source: diskIOSourceIOKit, sampledAt: at}
	if err != nil || len(counters) == 0 {
		*s = diskIOSampler{}
		result.state = diskIOMissing
		if err != nil && !errors.Is(err, errDarwinDiskIOStatsMissing) {
			result.state = diskIOFailed
		}
		return result
	}

	previous, lastAt := s.previous, s.lastAt
	// The source returns a new map per read. A complete but incompatible
	// observation becomes the next baseline; no deltas cross the change.
	s.previous, s.lastAt = counters, at
	if previous == nil {
		result.state = diskIOWarmup
		return result
	}

	elapsed := at.Sub(lastAt)
	if elapsed <= 0 {
		*s = diskIOSampler{}
		result.state = diskIOInvalidInterval
		return result
	}
	if len(previous) != len(counters) {
		result.state = diskIODevicesChanged
		return result
	}

	var read, write float64
	var reset bool
	for id, before := range previous {
		after, ok := counters[id]
		if !ok {
			result.state = diskIODevicesChanged
			return result
		}
		if after.readBytes < before.readBytes || after.writeBytes < before.writeBytes {
			reset = true
			continue
		}
		read += float64(after.readBytes - before.readBytes)
		write += float64(after.writeBytes - before.writeBytes)
	}
	if reset {
		result.state = diskIOCountersReset
		return result
	}

	result.state, result.interval = diskIOReady, elapsed
	result.readRate = read / (1 << 20) / elapsed.Seconds()
	result.writeRate = write / (1 << 20) / elapsed.Seconds()
	return result
}

func counterDelta(current, previous uint64) uint64 {
	if current < previous {
		return 0
	}
	return current - previous
}

// collectTrashSize returns the total size in bytes of ~/.Trash and whether
// the result is approximate (true when the 2s timeout was reached or any entry
// could not be read).
func collectTrashSize() (uint64, bool) {
	trashSizeCacheMu.Lock()
	if !trashSizeCachedAt.IsZero() && time.Since(trashSizeCachedAt) < trashSizeCacheTTL {
		value := trashSizeCachedValue
		approx := trashSizeCachedApprox
		trashSizeCacheMu.Unlock()
		return value, approx
	}
	trashSizeCacheMu.Unlock()

	total, approx := scanTrashSize()

	trashSizeCacheMu.Lock()
	trashSizeCachedValue = total
	trashSizeCachedApprox = approx
	trashSizeCachedAt = time.Now()
	trashSizeCacheMu.Unlock()

	return total, approx
}

func scanTrashSize() (uint64, bool) {
	home, err := os.UserHomeDir()
	if err != nil {
		return 0, true
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	var total uint64
	var incomplete bool
	trashPath := filepath.Join(home, ".Trash")
	_ = filepath.WalkDir(trashPath, func(path string, d fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return fs.SkipAll
		}
		if err != nil {
			// An absent Trash is empty. Other errors leave some of the
			// requested tree unmeasured.
			if path != trashPath || d != nil || !errors.Is(err, fs.ErrNotExist) {
				incomplete = true
			}
			return nil
		}
		if d.Type()&fs.ModeSymlink != 0 {
			return nil
		}
		if !d.IsDir() {
			if info, err := d.Info(); err == nil {
				total += uint64(info.Size())
			} else {
				incomplete = true
			}
		}
		return nil
	})
	return total, incomplete || ctx.Err() != nil
}
