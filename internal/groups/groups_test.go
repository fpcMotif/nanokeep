package groups

import (
	"slices"
	"testing"

	"github.com/fpcMotif/nanokeep/internal/procs"
)

const me = 501

func names(t Table) []string {
	out := make([]string, len(t.Groups))
	for i, g := range t.Groups {
		out[i] = g.Name
	}
	return out
}

func TestProcessesGroupUnderTheirOutermostApp(t *testing.T) {
	zed := "/Applications/Zed.app"
	items := []procs.Proc{
		{PID: 10, UID: me, Name: "Zed", Bundle: zed, Memory: 300, CPU: 2, Threads: 20, Known: true},
		{PID: 11, UID: me, Name: "Zed Helper", Bundle: zed, Memory: 200, CPU: 1, Threads: 5, Known: true},
		{PID: 12, UID: me, Name: "zsh", Memory: 50, Known: true},
		{PID: 1, UID: 0, Name: "launchd", Memory: 900, Known: true},
	}
	expanded := map[string]bool{}
	tb := Build(items, Options{Show: All, UID: me}, expanded)
	if got := names(tb); !slices.Equal(got, []string{"launchd", "Zed", "zsh"}) {
		t.Fatalf("groups %v", got)
	}
	g := tb.Groups[1]
	if len(g.Members) != 2 || g.Memory != 500 || g.Threads != 25 || g.PID != 10 || g.CPU != 3 || !g.Known {
		t.Errorf("Zed group %+v", g)
	}
	if len(tb.Rows) != 3 {
		t.Errorf("collapsed rows %d, want 3", len(tb.Rows))
	}
	expanded[g.Key] = true
	tb = Build(items, Options{Show: All, UID: me}, expanded)
	if len(tb.Rows) != 5 {
		t.Fatalf("expanded rows %d, want 5", len(tb.Rows))
	}
	var pids []int32
	for _, r := range tb.Rows {
		if r.Proc != nil {
			pids = append(pids, r.Proc.PID)
		}
	}
	slices.Sort(pids)
	if !slices.Equal(pids, []int32{10, 11}) {
		t.Errorf("member rows %v, want 10 and 11", pids)
	}
	if got := names(Build(items, Options{Show: Apps, UID: me}, expanded)); !slices.Equal(got, []string{"Zed"}) {
		t.Errorf("apps %v", got)
	}
	if got := names(Build(items, Options{Show: System, UID: me}, expanded)); !slices.Equal(got, []string{"launchd"}) {
		t.Errorf("system %v", got)
	}
	if got := names(Build(items, Options{Show: Mine, UID: me, Sort: Name}, expanded)); !slices.Equal(got, []string{"Zed", "zsh"}) {
		t.Errorf("mine by name %v", got)
	}
	if tb := Build(items, Options{Show: All, UID: me, Query: " helper "}, expanded); tb.Shown != 1 {
		t.Errorf("search shows %d, want 1", tb.Shown)
	}
}

func TestSearchingProcessesRanksGroupsByMatch(t *testing.T) {
	items := []procs.Proc{
		{PID: 1, UID: me, Name: "zsh", Memory: 900},
		{PID: 2, UID: me, Name: "lemonaded", Memory: 800},
		{PID: 3, UID: me, Name: "Activity Monitor", Bundle: "/Applications/Activity Monitor.app", Memory: 700},
		{PID: 4, UID: me, Name: "monitorpro", Bundle: "/Applications/Monitor Pro.app", Memory: 100},
	}
	got := names(Build(items, Options{Show: All, UID: me, Query: "mon"}, nil))
	if !slices.Equal(got, []string{"Monitor Pro", "Activity Monitor", "lemonaded"}) {
		t.Errorf("ranked %v", got)
	}
}

func TestEachColumnSortsAndASecondClickReverses(t *testing.T) {
	items := []procs.Proc{
		{PID: 30, UID: 0, Name: "beta", User: "root", CPU: 9, Memory: 100, Threads: 1, DiskRate: 5, CPUTimeNs: 70, Known: true},
		{PID: 10, UID: me, Name: "Alpha", User: "me", CPU: 1, Memory: 300, Threads: 3, DiskRate: 1, CPUTimeNs: 90, Known: true},
		{PID: 20, UID: me, Name: "gamma", User: "me", CPU: 5, Memory: 200, Threads: 2, DiskRate: 9, CPUTimeNs: 80, Known: true},
	}
	cases := []struct {
		sort Sort
		want []string
	}{
		{Name, []string{"Alpha", "beta", "gamma"}},
		{CPU, []string{"beta", "gamma", "Alpha"}},
		{Memory, []string{"Alpha", "gamma", "beta"}},
		{Threads, []string{"Alpha", "gamma", "beta"}},
		{Disk, []string{"gamma", "beta", "Alpha"}},
		{Time, []string{"Alpha", "gamma", "beta"}},
		{PID, []string{"Alpha", "gamma", "beta"}},
		{User, []string{"Alpha", "gamma", "beta"}},
	}
	for _, c := range cases {
		got := names(Build(items, Options{Show: All, UID: me, Sort: c.sort}, nil))
		if !slices.Equal(got, c.want) {
			t.Errorf("%v: %v, want %v", c.sort, got, c.want)
		}
		reversed := names(Build(items, Options{Show: All, UID: me, Sort: c.sort, Reversed: true}, nil))
		backward := slices.Clone(c.want)
		slices.Reverse(backward)
		if c.sort != User && !slices.Equal(reversed, backward) {
			t.Errorf("%v reversed: %v", c.sort, reversed)
		}
	}
}

func TestSortsNameTheirColumns(t *testing.T) {
	for s := Name; s <= User; s++ {
		back, ok := SortNamed(s.String())
		if !ok || back != s {
			t.Errorf("SortNamed(%q) = %v, %v", s.String(), back, ok)
		}
	}
	if _, ok := SortNamed("nope"); ok {
		t.Error("an unknown column sorts")
	}
}
