package main

import (
	"embed"
	"fmt"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"

	"github.com/egoist/mygo"
	"soundwave/audio"
)

//go:embed web/*
var webAssets embed.FS

// AudioUpdate pushes real-time per-app audio levels, bands, and state to the frontend.
var AudioUpdate = mygo.NewEvent[audio.Snapshot]("audio:update")

// PinChanged notifies the frontend when pinned floating state changes.
var PinChanged = mygo.NewEvent[bool]("window:pin")

type AppController struct {
	engine *audio.Engine

	mu        sync.Mutex
	win       *mygo.Window
	tray      *mygo.Tray
	pinned    atomic.Bool
	visible   atomic.Bool
	quitting  atomic.Bool
	seenIcons map[string]bool
	stopCh    chan struct{}
}

func NewAppController(eng *audio.Engine) *AppController {
	c := &AppController{
		engine:    eng,
		seenIcons: make(map[string]bool),
		stopCh:    make(chan struct{}),
	}
	c.pinned.Store(true) // Start pinned so user sees the window immediately on launch
	return c
}

// --- Bound IPC methods exposed to the frontend ---

func (c *AppController) GetSnapshot() audio.Snapshot {
	snap := c.engine.Snapshot(true)
	c.mu.Lock()
	for _, a := range snap.Apps {
		if a.Icon != "" {
			c.seenIcons[a.ID] = true
		}
	}
	c.mu.Unlock()
	return snap
}

func (c *AppController) SetMasterVolume(vol float64) error {
	return c.engine.SetMasterVolume(vol)
}

func (c *AppController) SetMasterMute(muted bool) error {
	mygo.Haptics.Medium()
	return c.engine.SetMasterMute(muted)
}

func (c *AppController) SetOutputDevice(deviceID uint32) error {
	mygo.Haptics.Selection()
	return c.engine.SetDefaultOutputDevice(deviceID)
}

func (c *AppController) SetAppVolume(appID string, vol float64) error {
	return c.engine.SetAppVolume(appID, vol)
}

func (c *AppController) SetAppMute(appID string, muted bool) error {
	mygo.Haptics.Medium()
	return c.engine.SetAppMute(appID, muted)
}

func (c *AppController) SetAppMonitor(appID string, enabled bool) error {
	return c.engine.SetAppMonitor(appID, enabled)
}

func (c *AppController) ResetAllApps() error {
	mygo.Haptics.Success()
	c.engine.ResetAllApps()
	return nil
}

func (c *AppController) IsPinned() bool {
	return c.pinned.Load()
}

func (c *AppController) TogglePin() bool {
	next := !c.pinned.Load()
	c.pinned.Store(next)
	mygo.Haptics.Selection()

	c.mu.Lock()
	w := c.win
	c.mu.Unlock()
	if w != nil {
		w.SetAlwaysOnTop(next)
		w.SetVisibleOnAllWorkspaces(next)
		_ = PinChanged.Emit(w, next)
	}
	return next
}

func (c *AppController) HideWindow() {
	c.mu.Lock()
	w := c.win
	c.mu.Unlock()
	if w != nil {
		w.Hide()
		c.visible.Store(false)
	}
}

func (c *AppController) TriggerHaptic(kind string) {
	switch kind {
	case "light":
		mygo.Haptics.Light()
	case "medium":
		mygo.Haptics.Medium()
	case "heavy":
		mygo.Haptics.Heavy()
	case "success":
		mygo.Haptics.Success()
	case "warning":
		mygo.Haptics.Warning()
	case "selection":
		mygo.Haptics.Selection()
	}
}

func (c *AppController) QuitApp() {
	c.quitting.Store(true)
	mygo.App.Quit()
}

// --- Window & Tray management ---

func (c *AppController) toggleWindowFromTray() {
	c.mu.Lock()
	w := c.win
	t := c.tray
	c.mu.Unlock()
	if w == nil {
		return
	}

	if w.IsVisible() && w.IsFocused() {
		w.Hide()
		c.visible.Store(false)
		return
	}

	// Position neatly under the menu bar tray icon when not pinned
	if t != nil && !c.pinned.Load() {
		b := t.Bounds()
		winW, _ := w.Size()
		if winW <= 0 {
			winW = 430
		}
		if b.Width > 0 {
			x := b.X + b.Width/2 - winW/2
			y := b.Y + b.Height + 6
			if x < 12 {
				x = 12
			}
			w.SetPosition(x, y)
		}
	}

	w.Show()
	w.Focus()
	c.visible.Store(true)
}

func (c *AppController) startTelemetryLoop() {
	go func() {
		for {
			delay := 45 * time.Millisecond
			if !c.visible.Load() {
				delay = 900 * time.Millisecond
			}
			select {
			case <-c.stopCh:
				return
			case <-time.After(delay):
			}

			c.mu.Lock()
			w := c.win
			c.mu.Unlock()
			if w == nil || !c.visible.Load() {
				continue
			}

			// Fetch snapshot without re-encoding icons every frame; fetch icons only for newly seen apps
			snap := c.engine.Snapshot(false)
			needIcons := false
			c.mu.Lock()
			for _, a := range snap.Apps {
				if !c.seenIcons[a.ID] {
					needIcons = true
					break
				}
			}
			c.mu.Unlock()

			if needIcons {
				snap = c.engine.Snapshot(true)
				c.mu.Lock()
				for _, a := range snap.Apps {
					if a.Icon != "" {
						c.seenIcons[a.ID] = true
					}
				}
				c.mu.Unlock()
			}

			_ = AudioUpdate.Emit(w, snap)
		}
	}()
}

func main() {
	sub, err := fs.Sub(webAssets, "web")
	if err != nil {
		log.Fatal(err)
	}
	mygo.SetFrontend(sub)

	eng := audio.NewEngine()
	ctrl := NewAppController(eng)

	mygo.BindAs("Audio", ctrl)

	// Optional CLI mode to inspect generated TypeScript/JS bridge
	if os.Getenv("SOUNDWAVE_DUMP_TS") == "1" {
		ts, err := mygo.GenerateTypeScript()
		if err != nil {
			log.Fatal(err)
		}
		fmt.Println(string(ts))
		return
	}

	mygo.App.SetName("SoundWave")
	mygo.App.SetVersion("1.0.0")
	// Keep as menu bar accessory app (no cluttered Dock icon)
	mygo.App.SetActivationPolicy(mygo.ActivationPolicyAccessory)
	mygo.Theme.SetSource(mygo.ThemeLight)

	mygo.App.OnBeforeQuit(func(e *mygo.QuitEvent) {
		ctrl.quitting.Store(true)
	})

	mygo.App.OnWillQuit(func(e *mygo.QuitEvent) {
		ctrl.quitting.Store(true)
		select {
		case <-ctrl.stopCh:
		default:
			close(ctrl.stopCh)
		}
		eng.Shutdown()
	})

	mygo.App.WhenReady(func() {
		win := mygo.NewWindow(mygo.WindowOptions{
			Title:           "SoundWave",
			URL:             "/",
			Width:           420,
			Height:          610,
			MinWidth:        380,
			MinHeight:       460,
			Frameless:       true,
			CornerRadius:    22,
			Vibrancy:        mygo.VibrancyGlass,
			BackgroundColor: "#f5f6fadd",
			AlwaysOnTop:     true,
			Hidden:          true,
		})

		ctrl.mu.Lock()
		ctrl.win = win
		ctrl.mu.Unlock()

		win.SetVisibleOnAllWorkspaces(true)

		win.OnReadyToShow(func() {
			win.Show()
			win.Focus()
			ctrl.visible.Store(true)

			if capPath := os.Getenv("SOUNDWAVE_CAPTURE_PATH"); capPath != "" {
				go func() {
					time.Sleep(1100 * time.Millisecond)
					pngBytes, err := win.CapturePage()
					if err != nil {
						log.Printf("capture error: %v", err)
					} else {
						_ = os.MkdirAll(filepath.Dir(capPath), 0o755)
						_ = os.WriteFile(capPath, pngBytes, 0o644)
					}
					ctrl.quitting.Store(true)
					mygo.App.Quit()
				}()
			}
		})

		// Auto-hide when unfocused if not pinned as a floating window
		win.OnBlur(func() {
			if !ctrl.pinned.Load() {
				win.Hide()
				ctrl.visible.Store(false)
			}
		})

		win.OnClose(func(e *mygo.CloseEvent) {
			if ctrl.quitting.Load() {
				return
			}
			e.PreventDefault()
			win.Hide()
			ctrl.visible.Store(false)
		})

		trayMenu := mygo.NewMenu([]*mygo.MenuItem{
			{
				Label: "显示 / 隐藏 SoundWave",
				Click: func(_ *mygo.MenuItem, _ *mygo.Window) {
					ctrl.toggleWindowFromTray()
				},
			},
			{
				Label: "重置全部应用音量",
				Click: func(_ *mygo.MenuItem, _ *mygo.Window) {
					_ = ctrl.ResetAllApps()
				},
			},
			mygo.Separator(),
			{
				Label: "退出 SoundWave",
				Click: func(_ *mygo.MenuItem, _ *mygo.Window) {
					ctrl.QuitApp()
				},
			},
		})

		tray, err := mygo.NewTray(mygo.TrayOptions{
			ID:             "com.soundwave.tray",
			Icon:           generateTrayIconPNG(),
			IconIsTemplate: true,
			ToolTip:        "SoundWave — 分应用音量与动效调音台",
		})
		if err != nil {
			log.Printf("tray init error: %v", err)
		} else {
			ctrl.mu.Lock()
			ctrl.tray = tray
			ctrl.mu.Unlock()

			tray.OnClick(func() {
				ctrl.toggleWindowFromTray()
			})
			tray.OnRightClick(func() {
				tray.SetMenu(trayMenu)
				tray.PopUpMenu()
				tray.SetMenu(nil)
			})
		}

		ctrl.startTelemetryLoop()
	})

	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}
