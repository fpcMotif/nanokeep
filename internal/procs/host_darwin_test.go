package procs

import (
	"os"
	"os/exec"
	"os/user"
	"syscall"
	"testing"
	"time"
)

func TestTheHostRechecksAProcessBeforeASignal(t *testing.T) {
	rows, err := Read()
	if err != nil {
		t.Fatal(err)
	}
	me := int32(os.Getpid())
	for _, r := range rows {
		if r.PID != me {
			continue
		}
		if !SameProcess(me, r.Start, r.UUID) {
			t.Error("this process does not match its own start time and UUID")
		}
		if SameProcess(me, r.Start+1, r.UUID) {
			t.Error("a different start time matches")
		}
		return
	}
	t.Fatal("this process is not in the sample")
}

func TestTheHostNamesUsers(t *testing.T) {
	u, err := user.Current()
	if err != nil {
		t.Fatal(err)
	}
	if got := UserName(uint32(os.Getuid())); got != u.Username {
		t.Errorf("UserName = %q, want %q", got, u.Username)
	}
	if got := UserName(0); got != "root" {
		t.Errorf("UserName(0) = %q, want root", got)
	}
}

func TestTheHostQuitsAChildWithATerminateAndRefusesItself(t *testing.T) {
	child := exec.Command("/bin/sleep", "30")
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- child.Wait() }()
	rows, err := Read()
	if err != nil {
		t.Fatal(err)
	}
	s := NewSampler(UserName)
	var target, self Proc
	for _, p := range s.Update(rows, time.Now()) {
		switch p.PID {
		case int32(child.Process.Pid):
			target = p
		case int32(os.Getpid()):
			self = p
		}
	}
	if TerminateApp(target.PID, "/Applications/Safari.app") {
		t.Error("a process that is not an app was asked to quit the AppKit way")
	}
	q := HostQuitter()
	if out := q.Quit([]Proc{self}, false); out.Failed != 1 || out.Why != ErrItself {
		t.Errorf("quitting itself: %+v", out)
	}
	if out := q.Quit([]Proc{target}, false); out.Failed != 0 || out.Lead != target.PID {
		t.Fatalf("quitting the child: %+v", out)
	}
	select {
	case err := <-done:
		ws, _ := child.ProcessState.Sys().(syscall.WaitStatus)
		if err == nil || ws.Signal() != syscall.SIGTERM {
			t.Errorf("child ended with %v, want SIGTERM", err)
		}
	case <-time.After(5 * time.Second):
		_ = child.Process.Kill()
		t.Fatal("the child did not quit")
	}
}
