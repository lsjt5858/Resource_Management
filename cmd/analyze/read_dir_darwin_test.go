//go:build darwin

package main

import (
	"crypto/rand"
	"encoding/binary"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

func TestReadScanDirMatchesStdlibAndCloneAccounting(t *testing.T) {
	root := t.TempDir()

	plain := filepath.Join(root, "alpha.bin")
	empty := filepath.Join(root, "empty.txt")
	unicodeName := filepath.Join(root, "报告-café.dat")
	subDir := filepath.Join(root, "subdir")
	if err := os.MkdirAll(subDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(empty, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(unicodeName, []byte("unicode-payload"), 0o644); err != nil {
		t.Fatal(err)
	}

	payload := make([]byte, 1<<20)
	if _, err := rand.Read(payload); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(plain, payload, 0o644); err != nil {
		t.Fatal(err)
	}

	hardlink := filepath.Join(root, "alpha-hardlink.bin")
	if err := os.Link(plain, hardlink); err != nil {
		t.Fatal(err)
	}

	sparse := filepath.Join(root, "sparse.img")
	sf, err := os.OpenFile(sparse, os.O_CREATE|os.O_RDWR|os.O_TRUNC, 0o644)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := sf.WriteAt([]byte("tail"), 4<<20); err != nil {
		sf.Close()
		t.Fatal(err)
	}
	if err := sf.Close(); err != nil {
		t.Fatal(err)
	}

	cloneShared := filepath.Join(root, "clone-shared.bin")
	cloneEdited := filepath.Join(root, "clone-edited.bin")
	clonesCreated := true
	for _, dst := range []string{cloneShared, cloneEdited} {
		if err := unix.Clonefile(plain, dst, 0); err != nil {
			if errors.Is(err, unix.ENOTSUP) || errors.Is(err, unix.EXDEV) {
				clonesCreated = false
				break
			}
			t.Fatalf("clonefile %s: %v", dst, err)
		}
	}
	if clonesCreated {
		ef, err := os.OpenFile(cloneEdited, os.O_RDWR, 0)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := ef.WriteAt([]byte{0x5A}, 64); err != nil {
			ef.Close()
			t.Fatal(err)
		}
		if err := ef.Close(); err != nil {
			t.Fatal(err)
		}
	}

	fileLink := filepath.Join(root, "link-file")
	dirLink := filepath.Join(root, "link-dir")
	brokenLink := filepath.Join(root, "link-broken")
	if err := os.Symlink(plain, fileLink); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(subDir, dirLink); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(root, "does-not-exist"), brokenLink); err != nil {
		t.Fatal(err)
	}

	// An access timestamp may change between the bulk snapshot and the later
	// per-entry stat. Set both observations explicitly on a single fixture.
	firstAccess := time.Now().Add(24 * time.Hour).Truncate(time.Second)
	secondAccess := firstAccess.Add(time.Minute)
	modified := firstAccess.Add(-time.Hour)
	if err := os.Chtimes(empty, firstAccess, modified); err != nil {
		t.Fatal(err)
	}
	bulkEntries, err := readScanDir(root)
	if err != nil {
		t.Fatalf("readScanDir: %v", err)
	}
	if err := os.Chtimes(empty, secondAccess, modified); err != nil {
		t.Fatal(err)
	}
	stdEntries, err := readScanDirStdlib(root)
	if err != nil {
		t.Fatalf("readScanDirStdlib: %v", err)
	}
	if len(bulkEntries) != len(stdEntries) {
		t.Fatalf("entry count %d, want %d", len(bulkEntries), len(stdEntries))
	}

	var bulkSeen, stdSeen sync.Map
	var bulkTotal, stdTotal int64
	checkedTimes := false
	for i := range bulkEntries {
		b := &bulkEntries[i]
		s := &stdEntries[i]
		if b.Name() != s.Name() {
			t.Fatalf("entry %d name %q, want %q", i, b.Name(), s.Name())
		}
		if b.Type() != s.Type() {
			t.Fatalf("entry %s type %v, want %v", b.Name(), b.Type(), s.Type())
		}
		fullPath := filepath.Join(root, b.Name())
		if b.IsDir() {
			// 直接目录同样从既有 bulk 元数据取 mtime，不额外 stat；与 stdlib 对齐。
			info, err := s.dirEntry.Info()
			if err != nil {
				t.Fatalf("stdlib info %s: %v", s.Name(), err)
			}
			if !b.bulkModTime().Equal(info.ModTime()) {
				t.Fatalf("dir %s bulk mod time %v, want stdlib %v", b.Name(), b.bulkModTime(), info.ModTime())
			}
			continue
		}
		if b.Type()&os.ModeSymlink != 0 {
			continue
		}
		if !b.bulkOK {
			t.Fatalf("regular file %s should carry bulk attributes", b.Name())
		}

		bSize, bAttr, bAccess, bMod, err := b.countableSize(fullPath, &bulkSeen)
		if err != nil {
			t.Fatalf("bulk countableSize %s: %v", b.Name(), err)
		}
		sSize, sAttr, sAccess, sMod, err := s.countableSize(fullPath, &stdSeen)
		if err != nil {
			t.Fatalf("std countableSize %s: %v", s.Name(), err)
		}
		if bSize != sSize || bAttr != sAttr {
			t.Fatalf("entry %s bulk=(%d,%v) want std=(%d,%v)", b.Name(), bSize, bAttr, sSize, sAttr)
		}
		if fullPath == empty {
			checkedTimes = true
			if !bAccess.Equal(firstAccess) || !sAccess.Equal(secondAccess) {
				t.Fatalf("bulk and stdlib access times = %v, %v; want %v, %v", bAccess, sAccess, firstAccess, secondAccess)
			}
			if !bMod.Equal(modified) {
				t.Fatalf("bulk mod time = %v; want %v", bMod, modified)
			}
		}
		if !bMod.Equal(sMod) {
			t.Fatalf("entry %s mod time %v, want %v", b.Name(), bMod, sMod)
		}
		bulkTotal += bSize
		stdTotal += sSize
	}

	if !checkedTimes {
		t.Fatal("timestamp fixture was not checked")
	}
	if bulkTotal != stdTotal {
		t.Fatalf("bulk total %d, want %d", bulkTotal, stdTotal)
	}
}

func TestDecodeBulkScanEntryHandlesPerEntryErrorAndTruncatedRecords(t *testing.T) {
	if _, ok := decodeBulkScanEntry("/tmp", make([]byte, 20)); ok {
		t.Fatal("expected short record to be skipped")
	}

	// Build a minimal record with ATTR_CMN_ERROR + ATTR_CMN_NAME ("locked\0").
	rec := make([]byte, 48)
	binary.LittleEndian.PutUint32(rec[0:4], uint32(len(rec)))
	binary.LittleEndian.PutUint32(rec[4:8], attrCmnError|attrCmnName)
	binary.LittleEndian.PutUint32(rec[24:28], uint32(unix.EACCES))
	// attrreference_t at offset 28 pointing to offset 36 ("locked\0", 7 bytes).
	binary.LittleEndian.PutUint32(rec[28:32], 8)
	binary.LittleEndian.PutUint32(rec[32:36], 7)
	copy(rec[36:], "locked\x00")

	entry, ok := decodeBulkScanEntry("/tmp", rec)
	if !ok {
		t.Fatal("expected error entry to decode")
	}
	if entry.Name() != "locked" || !errors.Is(entry.err, unix.EACCES) {
		t.Fatalf("got name=%q err=%v, want name=locked EACCES", entry.Name(), entry.err)
	}
}

func TestDecodeBulkScanEntryRequiresMountStatusAndAccTimeFlag(t *testing.T) {
	// Directory record omitting ATTR_DIR_MOUNTSTATUS must not claim bulkOK,
	// so mountpoint detection falls back to os.Lstat.
	dirRec := make([]byte, 48)
	binary.LittleEndian.PutUint32(dirRec[0:4], uint32(len(dirRec)))
	binary.LittleEndian.PutUint32(dirRec[4:8], attrCmnName|attrCmnDevID|attrCmnObjType)
	binary.LittleEndian.PutUint32(dirRec[24:28], 16) // name data offset from 24 -> 40
	binary.LittleEndian.PutUint32(dirRec[28:32], 4)  // "mnt\0"
	binary.LittleEndian.PutUint32(dirRec[32:36], 1)  // dev
	binary.LittleEndian.PutUint32(dirRec[36:40], vtypeDir)
	copy(dirRec[40:], "mnt\x00")

	dirEntry, ok := decodeBulkScanEntry("/tmp", dirRec)
	if !ok {
		t.Fatal("expected dir record to decode")
	}
	if dirEntry.bulkOK {
		t.Fatal("dir record without ATTR_DIR_MOUNTSTATUS must not set bulkOK")
	}

	// Directory record with DIR_MNTSTATUS_MNTPOINT sets mountPoint=true and bulkOK=false.
	mntRec := make([]byte, 52)
	binary.LittleEndian.PutUint32(mntRec[0:4], uint32(len(mntRec)))
	binary.LittleEndian.PutUint32(mntRec[4:8], attrCmnName|attrCmnDevID|attrCmnObjType)
	binary.LittleEndian.PutUint32(mntRec[12:16], attrDirMountStatus)
	binary.LittleEndian.PutUint32(mntRec[24:28], 20) // name offset from 24 -> 44
	binary.LittleEndian.PutUint32(mntRec[28:32], 4)
	binary.LittleEndian.PutUint32(mntRec[32:36], 1)
	binary.LittleEndian.PutUint32(mntRec[36:40], vtypeDir)
	binary.LittleEndian.PutUint32(mntRec[40:44], dirMntStatusMntPoint)
	copy(mntRec[44:], "vol\x00")

	mntEntry, ok := decodeBulkScanEntry("/tmp", mntRec)
	if !ok {
		t.Fatal("expected mountpoint dir record to decode")
	}
	if !mntEntry.mountPoint || mntEntry.bulkOK {
		t.Fatalf("got mountPoint=%v bulkOK=%v, want true, false", mntEntry.mountPoint, mntEntry.bulkOK)
	}

	// Regular file omitting ATTR_CMN_ACCTIME must report zero access time
	// rather than the Unix epoch (which would render as >56yr).
	fileRec := make([]byte, 80)
	binary.LittleEndian.PutUint32(fileRec[0:4], uint32(len(fileRec)))
	binary.LittleEndian.PutUint32(fileRec[4:8], attrCmnName|attrCmnDevID|attrCmnObjType|attrCmnFileID)
	binary.LittleEndian.PutUint32(fileRec[16:20], attrFileLinkCount|attrFileTotalSize|attrFileAllocSize)
	binary.LittleEndian.PutUint32(fileRec[24:28], 44) // name offset from 24 -> 68
	binary.LittleEndian.PutUint32(fileRec[28:32], 5)  // "a.db\0"
	binary.LittleEndian.PutUint32(fileRec[32:36], 1)  // dev
	binary.LittleEndian.PutUint32(fileRec[36:40], vtypeReg)
	binary.LittleEndian.PutUint64(fileRec[40:48], 42)   // ino
	binary.LittleEndian.PutUint32(fileRec[48:52], 1)    // nlink
	binary.LittleEndian.PutUint64(fileRec[52:60], 4096) // totalSize
	binary.LittleEndian.PutUint64(fileRec[60:68], 4096) // allocSize
	copy(fileRec[68:], "a.db\x00")

	fileEntry, ok := decodeBulkScanEntry("/tmp", fileRec)
	if !ok {
		t.Fatal("expected regular file record to decode")
	}
	if !fileEntry.bulkOK || fileEntry.hasAccTime || fileEntry.hasModTime {
		t.Fatalf("got bulkOK=%v hasAccTime=%v hasModTime=%v, want true, false, false", fileEntry.bulkOK, fileEntry.hasAccTime, fileEntry.hasModTime)
	}
	_, atime, mtime, err := fileEntry.actualSize("/tmp/a.db")
	if err != nil {
		t.Fatalf("actualSize: %v", err)
	}
	if !atime.IsZero() {
		t.Fatalf("actualSize access time = %v, want zero time", atime)
	}
	if !mtime.IsZero() {
		t.Fatalf("actualSize mod time = %v, want zero time", mtime)
	}
	_, _, ctime, mtime2, err := fileEntry.countableSize("/tmp/a.db", nil)
	if err != nil {
		t.Fatalf("countableSize: %v", err)
	}
	if !ctime.IsZero() {
		t.Fatalf("countableSize access time = %v, want zero time", ctime)
	}
	if !mtime2.IsZero() {
		t.Fatalf("countableSize mod time = %v, want zero time", mtime2)
	}
}

func TestDecodeBulkScanEntryReadsModTimeWhenRequested(t *testing.T) {
	rec := make([]byte, 96)
	binary.LittleEndian.PutUint32(rec[0:4], uint32(len(rec)))
	binary.LittleEndian.PutUint32(rec[4:8], attrCmnName|attrCmnDevID|attrCmnObjType|attrCmnModTime|attrCmnFileID)
	binary.LittleEndian.PutUint32(rec[12:16], attrFileLinkCount|attrFileTotalSize|attrFileAllocSize)

	// name attrreference: data offset 60 from 24 -> byte 84, "m.db\0"
	binary.LittleEndian.PutUint32(rec[24:28], 60)
	binary.LittleEndian.PutUint32(rec[28:32], 5)
	binary.LittleEndian.PutUint32(rec[32:36], 1) // dev
	binary.LittleEndian.PutUint32(rec[36:40], vtypeReg)
	modSec := int64(1_709_000_000)
	binary.LittleEndian.PutUint64(rec[40:48], uint64(modSec))
	binary.LittleEndian.PutUint64(rec[48:56], 0)  // nsec
	binary.LittleEndian.PutUint64(rec[56:64], 42) // ino
	binary.LittleEndian.PutUint32(rec[64:68], 1)  // nlink
	binary.LittleEndian.PutUint64(rec[68:76], 4096)
	binary.LittleEndian.PutUint64(rec[76:84], 4096)
	copy(rec[84:], "m.db\x00")

	entry, ok := decodeBulkScanEntry("/tmp", rec)
	if !ok {
		t.Fatal("expected regular file record to decode")
	}
	if !entry.hasModTime {
		t.Fatal("expected modtime attribute to be retained")
	}
	want := time.Unix(modSec, 0)
	if got := entry.bulkModTime(); !got.Equal(want) {
		t.Fatalf("bulk mod time %v, want %v", got, want)
	}
	if !entry.bulkAccessTime().IsZero() {
		t.Fatal("access time must stay zero when ATTR_CMN_ACCESSTIME was not requested")
	}
}

func TestReadScanDirRetriesInterruptedOpen(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "kept.txt"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	interrupts := 2
	t.Cleanup(func() { openDirFn = unix.Open })
	openDirFn = func(path string, mode int, perm uint32) (int, error) {
		if interrupts > 0 {
			interrupts--
			return -1, unix.EINTR
		}
		return unix.Open(path, mode, perm)
	}

	entries, err := readScanDir(root)
	if err != nil {
		t.Fatalf("readScanDir after EINTR: %v", err)
	}
	if interrupts != 0 || len(entries) != 1 || entries[0].name != "kept.txt" {
		t.Fatalf("interrupts left %d, entries %v", interrupts, entries)
	}
}

func TestDirectoryHoldsSocketRetriesInterruptedOpen(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "mole-sock-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	fd, err := unix.Socket(unix.AF_UNIX, unix.SOCK_STREAM, 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = unix.Close(fd) })
	if err := unix.Bind(fd, &unix.SockaddrUnix{Name: filepath.Join(dir, "s")}); err != nil {
		t.Fatal(err)
	}

	interrupts := 1
	t.Cleanup(func() { openDirFn = unix.Open })
	openDirFn = func(path string, mode int, perm uint32) (int, error) {
		if interrupts > 0 {
			interrupts--
			return -1, unix.EINTR
		}
		return unix.Open(path, mode, perm)
	}
	if !directoryHoldsSocket(dir) || interrupts != 0 {
		t.Fatalf("socket folder read as empty after EINTR (interrupts left %d)", interrupts)
	}
}
