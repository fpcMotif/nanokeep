package main

import (
	"slices"
	"testing"

	"github.com/egoist/mygo/ui"
	"github.com/fpcMotif/nanokeep/internal/procs"
)

const me = 501

type quitCall struct {
	pids  []int32
	force bool
}

func fixture() []procs.Proc {
	return []procs.Proc{
		{PID: 120, UID: me, Name: "Safari", Bundle: "/Applications/Safari.app", User: "me", CPU: 1, Memory: 900_000_000, Threads: 30, Known: true},
		{PID: 245, UID: me, Name: "canary", User: "me", CPU: 9, Memory: 100_000_000, Threads: 4, Known: true},
		{PID: 301, UID: me, Name: "canary", User: "me", CPU: 3, Memory: 50_000_000, Threads: 2, Known: true},
		{PID: 1, UID: 0, Name: "launchd", User: "root", Memory: 20_000_000, Known: true},
	}
}

func mount(t *testing.T) (*page, *ui.Tester, *[]quitCall) {
	t.Helper()
	var calls []quitCall
	p := newPage(me, func(targets []procs.Proc, force bool) procs.Outcome {
		c := quitCall{force: force}
		for _, x := range targets {
			c.pids = append(c.pids, x.PID)
		}
		calls = append(calls, c)
		return procs.Outcome{Lead: targets[0].PID}
	})
	p.procs.Set(fixture())
	tt := ui.NewTester(p.view, 1100, 720)
	t.Cleanup(func() {
		if u := tt.Untracked(); len(u) > 0 {
			t.Errorf("signals read once, outside any binding, at %v", u)
		}
	})
	return p, tt, &calls
}

func above(t *testing.T, tt *ui.Tester, upper, lower string) bool {
	t.Helper()
	a, ok := tt.Find(upper)
	b, ok2 := tt.Find(lower)
	if !ok || !ok2 {
		t.Fatalf("%q or %q not shown in %q", upper, lower, tt.Texts())
	}
	return a.Y < b.Y
}

func click(t *testing.T, tt *ui.Tester, label string) {
	t.Helper()
	if err := tt.Click(label); err != nil {
		t.Fatalf("click %q: %v (texts %q)", label, err, tt.Texts())
	}
}

func disabled(t *testing.T, tt *ui.Tester, name string) bool {
	t.Helper()
	a, ok := tt.AccessByRole(ui.RoleButton, name)
	if !ok {
		t.Fatalf("no button %q", name)
	}
	return a.Disabled
}

func TestTheDefaultViewShowsMyProcessesByMemory(t *testing.T) {
	_, tt, _ := mount(t)
	if tt.HasExactText("launchd") {
		t.Error("another user's process shows under Mine")
	}
	if !above(t, tt, "Safari", "canary") {
		t.Error("Safari, with more memory, is not first")
	}
	if !tt.HasText("3 shown in 2 groups · 4 in all") {
		t.Errorf("no count in %q", tt.Texts())
	}
	for _, title := range []string{"Name", "% CPU", "Memory", "Threads", "Disk", "CPU Time", "PID", "User"} {
		if !tt.HasExactText(title) {
			t.Errorf("no %q column", title)
		}
	}
	if !tt.HasExactText("900 MB") || !tt.HasExactText("1.0") {
		t.Errorf("Safari's values missing from %q", tt.Texts())
	}
}

func TestAColumnHeadSortsAndASecondClickReverses(t *testing.T) {
	p, tt, _ := mount(t)
	click(t, tt, "% CPU")
	if got := p.order.Peek(); got != (ui.SortOrder{Column: "cpu"}) {
		t.Errorf("order %+v after one click", got)
	}
	if !above(t, tt, "canary", "Safari") {
		t.Error("canary, the busiest, is not first by CPU")
	}
	click(t, tt, "% CPU")
	if got := p.order.Peek(); got != (ui.SortOrder{Column: "cpu", Descending: true}) {
		t.Errorf("order %+v after two clicks", got)
	}
	if !above(t, tt, "Safari", "canary") {
		t.Error("a second click did not reverse")
	}
	click(t, tt, "Name")
	if got := p.order.Peek(); got != (ui.SortOrder{Column: "name"}) {
		t.Errorf("order %+v after Name", got)
	}
	if !above(t, tt, "canary", "Safari") {
		t.Error("names do not sort from A")
	}
}

func TestTheFilterAndTheSearchNarrowTheRows(t *testing.T) {
	p, tt, _ := mount(t)
	click(t, tt, "All")
	if p.show.Peek() != 0 || !tt.HasExactText("launchd") {
		t.Errorf("All shows %q", tt.Texts())
	}
	click(t, tt, "System")
	if tt.HasExactText("Safari") || !tt.HasExactText("launchd") {
		t.Errorf("System shows %q", tt.Texts())
	}
	click(t, tt, "Mine")
	if err := tt.Focus("Search processes"); err != nil {
		t.Fatal(err)
	}
	tt.Type("saf")
	if p.query.Peek() != "saf" || !tt.HasExactText("Safari") || tt.HasExactText("canary") {
		t.Errorf("search shows %q", tt.Texts())
	}
}

func TestTheChevronExpandsAGroupWithMembers(t *testing.T) {
	_, tt, _ := mount(t)
	if _, ok := tt.AccessByRole(ui.RoleButton, "Expand Safari"); ok {
		t.Error("a group of one has a chevron")
	}
	if tt.HasExactText("301") {
		t.Error("a member shows before its group opens")
	}
	click(t, tt, "Expand canary")
	if !tt.HasExactText("301") {
		t.Errorf("members missing after expanding: %q", tt.Texts())
	}
	click(t, tt, "Collapse canary")
	if tt.HasExactText("301") {
		t.Error("members stay after collapsing")
	}
}

func TestQuitNeedsASelectionAndAConfirmation(t *testing.T) {
	p, tt, calls := mount(t)
	if !disabled(t, tt, "Quit") || !disabled(t, tt, "Force Quit") {
		t.Error("Quit is enabled with no selection")
	}
	click(t, tt, "Safari")
	if p.selected.Peek() != "group-/Applications/Safari.app" || disabled(t, tt, "Quit") {
		t.Fatalf("selected %q", p.selected.Peek())
	}
	click(t, tt, "Quit")
	if !tt.HasText("Quit Safari?") {
		t.Fatalf("no dialog in %q", tt.Texts())
	}
	if len(*calls) != 0 {
		t.Fatal("quit before confirming")
	}
	click(t, tt, "Quit")
	if len(*calls) != 1 || !slices.Equal((*calls)[0].pids, []int32{120}) || (*calls)[0].force {
		t.Errorf("quit calls %+v", *calls)
	}
	if tt.HasText("Quit Safari?") || p.selected.Peek() != "" {
		t.Errorf("dialog or selection stays: %q", p.selected.Peek())
	}
	if !tt.HasText("Asked to quit Safari") {
		t.Errorf("no toast in %q", tt.Texts())
	}
}

func TestForceQuitNamesTheProcessCountAndEscapeCancels(t *testing.T) {
	p, tt, calls := mount(t)
	click(t, tt, "canary")
	click(t, tt, "Force Quit")
	if !tt.HasText("Force quit canary (2 processes)?") {
		t.Fatalf("no dialog in %q", tt.Texts())
	}
	tt.Key(0, ui.KeyEscape)
	if tt.HasText("Force quit canary (2 processes)?") || p.selected.Peek() != "group-canary" || len(*calls) != 0 {
		t.Errorf("escape left dialog, selection %q, calls %+v", p.selected.Peek(), *calls)
	}
}

func TestARefreshKeepsTheSelection(t *testing.T) {
	p, tt, _ := mount(t)
	click(t, tt, "Safari")
	next := fixture()
	next[0].CPU = 42
	p.procs.Set(next)
	tt.Frame()
	if p.selected.Peek() != "group-/Applications/Safari.app" || disabled(t, tt, "Quit") {
		t.Errorf("selection after refresh %q", p.selected.Peek())
	}
	if !tt.HasExactText("42.0") {
		t.Errorf("refresh did not reach the row: %q", tt.Texts())
	}
}
