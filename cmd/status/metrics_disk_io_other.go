//go:build !darwin

package main

func (c *Collector) collectDiskIOSample() diskIOSample {
	return diskIOSample{}
}
