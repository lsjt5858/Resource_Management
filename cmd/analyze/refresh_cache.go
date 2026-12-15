//go:build darwin

package main

import (
	"errors"
	"io/fs"
	"syscall"
)

// refreshFailureKeepsPersistedCache classifies failures of an R-initiated
// cache-bypassing refresh. Transient failures (timeout, cancellation, generic
// non-permission I/O) must not drop the persisted good cache/overview snapshot:
// the refresh result is unknown, and retaining the previous complete
// measurement keeps the "timeout does not overwrite a complete cache" safety
// direction. Hard failures still invalidate persisted data: permission
// denials, and vanished paths (fs.ErrNotExist / ENOTDIR). The generic
// isTransientFailure helper treats vanished paths as retryable, so this policy
// excludes them explicitly rather than reusing that classification.
func refreshFailureKeepsPersistedCache(err error) bool {
	if !isTransientFailure(err) {
		return false
	}
	if errors.Is(err, fs.ErrNotExist) || errors.Is(err, syscall.ENOENT) || errors.Is(err, syscall.ENOTDIR) {
		return false
	}
	return true
}
