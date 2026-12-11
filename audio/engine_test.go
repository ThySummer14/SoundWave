package audio

import "testing"

func TestEngineSnapshot(t *testing.T) {
	eng := NewEngine()
	defer eng.Shutdown()

	snap := eng.Snapshot(true)
	t.Logf("Default Output: %s (id=%d, vol=%.2f, muted=%v)",
		snap.Master.DefaultDeviceName, snap.Master.DefaultDeviceID, snap.Master.Volume, snap.Master.Muted)
	t.Logf("Output Devices (%d):", len(snap.Devices))
	for _, d := range snap.Devices {
		t.Logf("  - [%d] %s (default=%v)", d.ID, d.Name, d.IsDefault)
	}
	t.Logf("Active Audio Apps (%d):", len(snap.Apps))
	for _, a := range snap.Apps {
		t.Logf("  - %s (pid=%d, running=%v, iconLen=%d)", a.Name, a.PID, a.IsRunning, len(a.Icon))
	}

	if snap.Master.DefaultDeviceID == 0 && len(snap.Devices) > 0 {
		t.Errorf("expected non-zero default device ID when devices exist")
	}
}
