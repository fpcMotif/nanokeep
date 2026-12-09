package procs

import (
	"errors"
	"slices"
	"syscall"
	"testing"
)

const (
	me          = 501
	self        = 900
	chromeMain  = 210
	chromeHelp  = 211
	chromePath  = "/Applications/Google Chrome.app"
	loginWindow = "/System/Library/CoreServices/loginwindow.app"
)

type sentSignal struct {
	pid int32
	sig syscall.Signal
}

type fakeHost struct {
	sent  []sentSignal
	asked []int32
	app   int32
	gone  map[int32]bool
	fail  map[int32]bool
}

func (h *fakeHost) quitter() Quitter {
	return Quitter{
		Self: self,
		UID:  me,
		Same: func(pid int32, _ uint64, _ [16]byte) bool { return !h.gone[pid] },
		Send: func(pid int32, sig syscall.Signal) error {
			if h.fail[pid] {
				return syscall.EPERM
			}
			h.sent = append(h.sent, sentSignal{pid, sig})
			return nil
		},
		AskApp: func(pid int32, bundle string) bool {
			h.asked = append(h.asked, pid)
			return pid == h.app && bundle == chromePath
		},
	}
}

func chrome() []Proc {
	return []Proc{
		{PID: chromeHelp, PPID: chromeMain, UID: me, Name: "Google Chrome Helper", Bundle: chromePath, Start: 2},
		{PID: chromeMain, PPID: 1, UID: me, Name: "Google Chrome", Bundle: chromePath, Start: 1},
	}
}

func TestQuitRefusesItselfOtherUsersTheSessionAndReusedPids(t *testing.T) {
	h := &fakeHost{gone: map[int32]bool{77: true}}
	q := h.quitter()
	cases := []struct {
		p    Proc
		want error
	}{
		{Proc{PID: self, UID: me}, ErrItself},
		{Proc{PID: 50, UID: 0}, ErrNotYours},
		{Proc{PID: 1, UID: me}, ErrProtected},
		{Proc{PID: 60, UID: me, Bundle: loginWindow}, ErrProtected},
		{Proc{PID: 77, UID: me, Start: 9}, ErrGone},
		{Proc{PID: 78, UID: me}, nil},
		{Proc{PID: 79, UID: me, Bundle: "/Applications/loginwindow.app", Start: 3}, nil},
	}
	for _, c := range cases {
		if got := q.May(c.p); !errors.Is(got, c.want) {
			t.Errorf("May(%+v) = %v, want %v", c.p, got, c.want)
		}
	}
}

func TestQuitAsksAnAppsMainProcessAndSignalsNoHelper(t *testing.T) {
	h := &fakeHost{app: chromeMain}
	got := h.quitter().Quit(chrome(), false)
	if len(h.sent) != 0 {
		t.Errorf("signals sent %v, want none", h.sent)
	}
	if len(h.asked) == 0 || h.asked[len(h.asked)-1] != chromeMain || h.asked[0] != chromeMain {
		t.Errorf("asked %v, want the main process first", h.asked)
	}
	if got.Lead != chromeMain || got.Failed != 0 {
		t.Errorf("outcome %+v", got)
	}
}

func TestQuitSignalsAProcessThatIsNotAnAppAndForceQuitNeverAsks(t *testing.T) {
	h := &fakeHost{}
	h.quitter().Quit(chrome(), false)
	want := []sentSignal{{chromeMain, syscall.SIGTERM}, {chromeHelp, syscall.SIGTERM}}
	if !slices.Equal(h.sent, want) {
		t.Errorf("quit sent %v, want %v", h.sent, want)
	}
	h = &fakeHost{app: chromeMain}
	h.quitter().Quit(chrome(), true)
	if len(h.asked) != 0 {
		t.Errorf("force quit asked %v", h.asked)
	}
	want = []sentSignal{{chromeMain, syscall.SIGKILL}, {chromeHelp, syscall.SIGKILL}}
	if !slices.Equal(h.sent, want) {
		t.Errorf("force quit sent %v, want %v", h.sent, want)
	}
}

func TestQuitSkipsGoneProcessesAndCountsFailures(t *testing.T) {
	h := &fakeHost{gone: map[int32]bool{chromeHelp: true}, fail: map[int32]bool{chromeMain: true}}
	got := h.quitter().Quit(chrome(), true)
	if got.Failed != 1 || !errors.Is(got.Why, ErrFailed) || got.Lead != 0 {
		t.Errorf("outcome %+v, want one failure that the signal did not take", got)
	}
}
