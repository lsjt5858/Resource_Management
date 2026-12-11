package main

import (
	"errors"
	"fmt"
	"sync"
	"time"

	"github.com/ebitengine/purego"
)

const (
	darwinDiskIOCoreFoundation = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"
	darwinDiskIOSInt64         = 4          // kCFNumberSInt64Type
	darwinDiskIOUTF8           = 0x08000100 // kCFStringEncodingUTF8
)

type darwinDiskIOAPI struct {
	serviceMatching func(string) uintptr
	getServices     func(uint32, uintptr, *uint32) int32
	iteratorNext    func(uint32) uint32
	iteratorValid   func(uint32) int32
	registryID      func(uint32, *uint64) int32
	createProperty  func(uint32, uintptr, uintptr, uint32) uintptr
	objectRelease   func(uint32) int32

	cfRelease      func(uintptr)
	cfTypeID       func(uintptr) uint
	cfDictValue    func(uintptr, uintptr) uintptr
	cfNumberFloat  func(uintptr) bool
	cfNumberValue  func(uintptr, int, *int64) bool
	dictionaryType uint
	numberType     uint
	statisticsKey  uintptr
	readKey        uintptr
	writeKey       uintptr
}

// The frameworks and immutable CFString keys stay live for the process. Only
// the local iterator, driver handles and property snapshots are read per tick.
var loadDarwinDiskIOAPI = sync.OnceValues(func() (_ *darwinDiskIOAPI, err error) {
	api := new(darwinDiskIOAPI)
	var cfString func(uintptr, string, uint32) uintptr
	var dictionaryType, numberType func() uint
	var libs []uintptr
	defer func() {
		if err == nil {
			return
		}
		for _, key := range [...]uintptr{api.statisticsKey, api.readKey, api.writeKey} {
			if key != 0 {
				api.cfRelease(key)
			}
		}
		for i := len(libs) - 1; i >= 0; i-- {
			_ = purego.Dlclose(libs[i])
		}
	}()
	frameworks := []struct {
		path    string
		symbols map[string]any
	}{
		{
			"/System/Library/Frameworks/IOKit.framework/IOKit",
			map[string]any{
				"IOServiceMatching":                 &api.serviceMatching,
				"IOServiceGetMatchingServices":      &api.getServices,
				"IOIteratorNext":                    &api.iteratorNext,
				"IOIteratorIsValid":                 &api.iteratorValid,
				"IORegistryEntryGetRegistryEntryID": &api.registryID,
				"IORegistryEntryCreateCFProperty":   &api.createProperty,
				"IOObjectRelease":                   &api.objectRelease,
			},
		},
		{
			darwinDiskIOCoreFoundation,
			map[string]any{
				"CFRelease":                 &api.cfRelease,
				"CFGetTypeID":               &api.cfTypeID,
				"CFDictionaryGetTypeID":     &dictionaryType,
				"CFDictionaryGetValue":      &api.cfDictValue,
				"CFNumberGetTypeID":         &numberType,
				"CFNumberIsFloatType":       &api.cfNumberFloat,
				"CFNumberGetValue":          &api.cfNumberValue,
				"CFStringCreateWithCString": &cfString,
			},
		},
	}
	for _, framework := range frameworks {
		lib, loadErr := purego.Dlopen(framework.path, purego.RTLD_LAZY|purego.RTLD_LOCAL)
		if loadErr != nil {
			return nil, fmt.Errorf("disk I/O load %s: %w", framework.path, loadErr)
		}
		libs = append(libs, lib)
		for name, target := range framework.symbols {
			addr, bindErr := purego.Dlsym(lib, name)
			if bindErr != nil {
				return nil, fmt.Errorf("disk I/O bind %s: %w", name, bindErr)
			}
			purego.RegisterFunc(target, addr)
		}
	}
	for _, key := range []struct {
		name   string
		target *uintptr
	}{
		{"Statistics", &api.statisticsKey},
		{"Bytes (Read)", &api.readKey},
		{"Bytes (Write)", &api.writeKey},
	} {
		ref := cfString(0, key.name, darwinDiskIOUTF8)
		if ref == 0 {
			return nil, fmt.Errorf("disk I/O create %s property key", key.name)
		}
		*key.target = ref
	}
	api.dictionaryType, api.numberType = dictionaryType(), numberType()
	return api, nil
})

func (c *Collector) collectDiskIOSample() diskIOSample {
	counters, err := readDarwinDiskIOCounters()
	// Full and fast collection can start at different offsets from the
	// snapshot clock. Measure the interval between the native reads.
	return c.diskIOSampler.observe(time.Now(), counters, err)
}

func readDarwinDiskIOCounters() (map[uint64]diskIOCounter, error) {
	api, err := loadDarwinDiskIOAPI()
	if err != nil {
		return nil, err
	}
	return api.readCounters()
}

func (api *darwinDiskIOAPI) readCounters() (map[uint64]diskIOCounter, error) {
	// Match the statistics owners directly. BSD names belong to media
	// entries, which can be re-created independently of these handles.
	matching := api.serviceMatching("IOBlockStorageDriver")
	if matching == 0 {
		return nil, errors.New("IOServiceMatching could not create disk driver query")
	}
	var iterator uint32
	// The matching dictionary is consumed even on failure.
	if status := api.getServices(0, matching, &iterator); status != 0 {
		return nil, fmt.Errorf("IOServiceGetMatchingServices (disk drivers): 0x%x", uint32(status))
	}
	if iterator == 0 {
		return nil, nil
	}
	defer api.objectRelease(iterator)

	counters := make(map[uint64]diskIOCounter)
	for driver := api.iteratorNext(iterator); driver != 0; driver = api.iteratorNext(iterator) {
		id, pair, err := api.readDriver(driver)
		api.objectRelease(driver)
		if err != nil {
			return nil, err // A partial set cannot establish an interval.
		}
		if _, exists := counters[id]; exists {
			return nil, errors.New("IOKit returned a duplicate disk driver registry ID")
		}
		counters[id] = pair
	}
	if api.iteratorValid(iterator) == 0 {
		return nil, errors.New("IOKit disk driver iterator was invalidated")
	}
	return counters, nil
}

func (api *darwinDiskIOAPI) readDriver(driver uint32) (uint64, diskIOCounter, error) {
	var id uint64
	if status := api.registryID(driver, &id); status != 0 {
		return 0, diskIOCounter{}, fmt.Errorf("IORegistryEntryGetRegistryEntryID (disk driver): 0x%x", uint32(status))
	}
	if id == 0 {
		return 0, diskIOCounter{}, errors.New("IOKit returned a zero disk driver registry ID")
	}
	statistics := api.createProperty(driver, api.statisticsKey, 0, 0)
	if statistics == 0 {
		return 0, diskIOCounter{}, fmt.Errorf("Statistics property: %w", errDarwinDiskIOStatsMissing)
	}
	defer api.cfRelease(statistics)
	pair, err := api.decodeCounters(statistics)
	return id, pair, err
}

func (api *darwinDiskIOAPI) decodeCounters(statistics uintptr) (diskIOCounter, error) {
	if api.cfTypeID(statistics) != api.dictionaryType {
		return diskIOCounter{}, errors.New("IOKit disk Statistics property is not a CFDictionary")
	}
	read, err := api.decodeByteCounter(statistics, api.readKey)
	if err != nil {
		return diskIOCounter{}, fmt.Errorf("Bytes (Read): %w", err)
	}
	write, err := api.decodeByteCounter(statistics, api.writeKey)
	if err != nil {
		return diskIOCounter{}, fmt.Errorf("Bytes (Write): %w", err)
	}
	return diskIOCounter{readBytes: read, writeBytes: write}, nil
}

func (api *darwinDiskIOAPI) decodeByteCounter(statistics, key uintptr) (uint64, error) {
	number := api.cfDictValue(statistics, key)
	if number == 0 {
		return 0, errDarwinDiskIOStatsMissing
	}
	if api.cfTypeID(number) != api.numberType || api.cfNumberFloat(number) {
		return 0, errors.New("IOKit disk byte counter is not an integer CFNumber")
	}
	var value int64
	if !api.cfNumberValue(number, darwinDiskIOSInt64, &value) || value < 0 {
		return 0, errors.New("IOKit disk byte counter is outside the nonnegative signed 64-bit range")
	}
	return uint64(value), nil
}
