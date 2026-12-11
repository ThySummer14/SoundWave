//go:build darwin

package audio

/*
#cgo CFLAGS: -x objective-c -fobjc-arc -mmacosx-version-min=14.2
#cgo LDFLAGS: -framework Foundation -framework AppKit -framework CoreAudio -framework AudioToolbox -lm
#include "engine_darwin.h"
#include <stdlib.h>
*/
import "C"
import (
	"sync"
	"unsafe"
)

type AppAudio struct {
	ID        string     `json:"id"`
	Name      string     `json:"name"`
	BundleID  string     `json:"bundleId"`
	PID       int32      `json:"pid"`
	IsRunning bool       `json:"isRunning"`
	IsTapped  bool       `json:"isTapped"`
	Volume    float64    `json:"volume"`
	Muted     bool       `json:"muted"`
	RMSLeft   float64    `json:"rmsLeft"`
	RMSRight  float64    `json:"rmsRight"`
	Peak      float64    `json:"peak"`
	Bands     [8]float64 `json:"bands"`
	Icon      string     `json:"icon,omitempty"`
}

type OutputDevice struct {
	ID        uint32 `json:"id"`
	UID       string `json:"uid"`
	Name      string `json:"name"`
	IsDefault bool   `json:"isDefault"`
}

type MasterState struct {
	Volume            float64 `json:"volume"`
	Muted             bool    `json:"muted"`
	DefaultDeviceID   uint32  `json:"defaultDeviceId"`
	DefaultDeviceUID  string  `json:"defaultDeviceUid"`
	DefaultDeviceName string  `json:"defaultDeviceName"`
	HasPermission     bool    `json:"hasPermission"`
}

type Snapshot struct {
	Master  MasterState    `json:"master"`
	Apps    []AppAudio     `json:"apps"`
	Devices []OutputDevice `json:"devices"`
}

type Engine struct {
	mu        sync.RWMutex
	iconCache map[string]string
}

func NewEngine() *Engine {
	C.sw_engine_init()
	return &Engine{
		iconCache: make(map[string]string),
	}
}

func (e *Engine) Shutdown() {
	C.sw_engine_shutdown()
}

func (e *Engine) getIcon(id string, pid int32, bundleID string) string {
	e.mu.RLock()
	if cached, ok := e.iconCache[id]; ok {
		e.mu.RUnlock()
		return cached
	}
	e.mu.RUnlock()

	cBundle := C.CString(bundleID)
	defer C.free(unsafe.Pointer(cBundle))
	cB64 := C.sw_get_app_icon_base64(C.int32_t(pid), cBundle)
	var icon string
	if cB64 != nil {
		icon = "data:image/png;base64," + C.GoString(cB64)
		C.sw_free_string(cB64)
	}

	e.mu.Lock()
	e.iconCache[id] = icon
	e.mu.Unlock()
	return icon
}

func (e *Engine) Snapshot(includeIcons bool) Snapshot {
	var cMaster C.SWMasterState
	C.sw_get_master_state(&cMaster)

	master := MasterState{
		Volume:            float64(cMaster.volume),
		Muted:             bool(cMaster.muted),
		DefaultDeviceID:   uint32(cMaster.default_device_id),
		DefaultDeviceUID:  C.GoString(&cMaster.default_device_uid[0]),
		DefaultDeviceName: C.GoString(&cMaster.default_device_name[0]),
		HasPermission:     bool(cMaster.has_permission),
	}

	var cApps [C.SW_MAX_APPS]C.SWAppInfo
	nApps := int(C.sw_list_apps(&cApps[0], C.SW_MAX_APPS))
	apps := make([]AppAudio, 0, nApps)
	for i := 0; i < nApps; i++ {
		ca := &cApps[i]
		id := C.GoString(&ca.id[0])
		bid := C.GoString(&ca.bundle_id[0])
		var bands [8]float64
		for b := 0; b < 8; b++ {
			bands[b] = float64(ca.bands[b])
		}
		item := AppAudio{
			ID:        id,
			Name:      C.GoString(&ca.name[0]),
			BundleID:  bid,
			PID:       int32(ca.pid),
			IsRunning: bool(ca.is_running),
			IsTapped:  bool(ca.is_tapped),
			Volume:    float64(ca.volume),
			Muted:     bool(ca.muted),
			RMSLeft:   float64(ca.rms_left),
			RMSRight:  float64(ca.rms_right),
			Peak:      float64(ca.peak),
			Bands:     bands,
		}
		if includeIcons {
			item.Icon = e.getIcon(id, item.PID, bid)
		}
		apps = append(apps, item)
	}

	var cDevs [C.SW_MAX_DEVICES]C.SWDeviceInfo
	nDevs := int(C.sw_list_output_devices(&cDevs[0], C.SW_MAX_DEVICES))
	devices := make([]OutputDevice, 0, nDevs)
	for i := 0; i < nDevs; i++ {
		cd := &cDevs[i]
		devices = append(devices, OutputDevice{
			ID:        uint32(cd.device_id),
			UID:       C.GoString(&cd.uid[0]),
			Name:      C.GoString(&cd.name[0]),
			IsDefault: bool(cd.is_default),
		})
	}

	return Snapshot{
		Master:  master,
		Apps:    apps,
		Devices: devices,
	}
}

func (e *Engine) SetMasterVolume(volume float64) error {
	C.sw_set_master_volume(C.float(volume))
	return nil
}

func (e *Engine) SetMasterMute(muted bool) error {
	C.sw_set_master_mute(C.bool(muted))
	return nil
}

func (e *Engine) SetDefaultOutputDevice(deviceID uint32) error {
	C.sw_set_default_output_device(C.uint32_t(deviceID))
	return nil
}

func (e *Engine) SetAppVolume(appID string, volume float64) error {
	cID := C.CString(appID)
	defer C.free(unsafe.Pointer(cID))
	C.sw_set_app_volume(cID, C.float(volume))
	return nil
}

func (e *Engine) SetAppMute(appID string, muted bool) error {
	cID := C.CString(appID)
	defer C.free(unsafe.Pointer(cID))
	C.sw_set_app_mute(cID, C.bool(muted))
	return nil
}

func (e *Engine) SetAppMonitor(appID string, enabled bool) error {
	cID := C.CString(appID)
	defer C.free(unsafe.Pointer(cID))
	C.sw_set_app_monitor(cID, C.bool(enabled))
	return nil
}

func (e *Engine) ResetAllApps() {
	C.sw_reset_all_apps()
}
