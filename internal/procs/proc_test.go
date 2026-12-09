package procs

import (
	"testing"
	"time"
)

func TestProcessesGroupUnderTheirOutermostApp(t *testing.T) {
	cases := map[string]string{
		"/Applications/Zed.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper": "/Applications/Zed.app",
		"/usr/libexec/logd": "",
	}
	for path, want := range cases {
		if got := OuterBundle(path); got != want {
			t.Errorf("OuterBundle(%q) = %q, want %q", path, got, want)
		}
	}
}

func TestDisplayNameIsTheInnermostAppOrTheFile(t *testing.T) {
	cases := map[string]string{
		"/Applications/Zed.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper": "Helper",
		"/Applications/Zed.app/Contents/MacOS/zed":                                   "Zed",
		"/usr/libexec/logd": "logd",
		"launchd":           "launchd",
	}
	for path, want := range cases {
		if got := DisplayName(path); got != want {
			t.Errorf("DisplayName(%q) = %q, want %q", path, got, want)
		}
	}
}

func TestBytesAndDurationsReadAsFinderShowsThem(t *testing.T) {
	bytes := map[uint64]string{999: "999 B", 1_500_000: "1.5 MB", 120_000_000_000: "120 GB"}
	for n, want := range bytes {
		if got := Bytes(n); got != want {
			t.Errorf("Bytes(%d) = %q, want %q", n, got, want)
		}
	}
	durations := map[time.Duration]string{
		1500 * time.Millisecond:                               "0:01.50",
		time.Hour + time.Minute + 5*time.Second:               "1:01:05",
		2*time.Minute + 3*time.Second + 4*time.Millisecond*10: "2:03.04",
	}
	for d, want := range durations {
		if got := Duration(uint64(d)); got != want {
			t.Errorf("Duration(%v) = %q, want %q", d, got, want)
		}
	}
}

func TestAGroupsRootProcessComesFirstWhenSignalled(t *testing.T) {
	ps := []Proc{{PID: 5, PPID: 3}, {PID: 3, PPID: 1}, {PID: 9, PPID: 5}}
	RootsFirst(ps)
	if ps[0].PID != 3 || ps[0].PPID != 1 {
		t.Errorf("first %+v, want 3 with parent 1", ps[0])
	}
}
