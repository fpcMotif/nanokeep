package procs

import (
	"math"
	"testing"
	"time"
)

func users(uid uint32) string {
	if uid == 501 {
		return "me"
	}
	return "root"
}

func byPID(rows []Proc) map[int32]Proc {
	out := make(map[int32]Proc, len(rows))
	for _, p := range rows {
		out[p.PID] = p
	}
	return out
}

func TestSamplerTurnsCountersIntoRates(t *testing.T) {
	s := NewSampler(users)
	t0 := time.Unix(1000, 0)
	zed := "/Applications/Zed.app/Contents/MacOS/zed"
	first := s.Update([]Raw{
		{PID: 10, UID: 501, Path: zed, Comm: "zed", Known: true, Start: 7, CPUTimeNs: 1e9, DiskBytes: 1000, Footprint: 300, Threads: 4},
		{PID: 1, UID: 0, Comm: "launchd"},
	}, t0)
	p := byPID(first)[10]
	if p.Name != "Zed" || p.Bundle != "/Applications/Zed.app" || p.User != "me" || !p.Known {
		t.Fatalf("first sample row %+v", p)
	}
	if p.CPU != 0 || p.DiskRate != 0 {
		t.Errorf("first sample has rates cpu %v disk %v, want none", p.CPU, p.DiskRate)
	}
	if p.Memory != 300 || p.Threads != 4 || p.CPUTimeNs != 1e9 {
		t.Errorf("first sample counters %+v", p)
	}
	l := byPID(first)[1]
	if l.Name != "launchd" || l.Known || l.User != "root" {
		t.Errorf("unreadable process %+v", l)
	}

	second := byPID(s.Update([]Raw{
		{PID: 10, UID: 501, Path: zed, Known: true, Start: 7, CPUTimeNs: 2e9, DiskBytes: 5000},
	}, t0.Add(2*time.Second)))
	p = second[10]
	if math.Abs(p.CPU-50) > 1e-9 || math.Abs(p.DiskRate-2000) > 1e-9 {
		t.Errorf("rates over 2 s: cpu %v%% disk %v B/s, want 50 and 2000", p.CPU, p.DiskRate)
	}

	reused := byPID(s.Update([]Raw{
		{PID: 10, UID: 501, Path: zed, Known: true, Start: 8, CPUTimeNs: 9e9, DiskBytes: 9000},
	}, t0.Add(4*time.Second)))
	if reused[10].CPU != 0 || reused[10].DiskRate != 0 {
		t.Errorf("a reused pid carries rates from the process before it: %+v", reused[10])
	}
}
