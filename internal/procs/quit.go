package procs

import (
	"errors"
	"fmt"
	"path"
	"slices"
	"strings"
	"syscall"
)

var (
	ErrItself    = errors.New("nanokeep can't quit itself here")
	ErrNotYours  = errors.New("it belongs to another user")
	ErrProtected = errors.New("macOS needs it running, and quitting it would log you out")
	ErrGone      = errors.New("the process is gone")
	ErrFailed    = errors.New("the process didn't take the signal")
)

const systemRoot = "/System/"

var sessionApps = []string{"loginwindow.app"}

func EndsSession(p Proc) bool {
	if p.PID <= 1 {
		return true
	}
	return strings.HasPrefix(p.Bundle, systemRoot) && slices.Contains(sessionApps, path.Base(p.Bundle))
}

type Quitter struct {
	Self   int32
	UID    uint32
	Same   func(pid int32, start uint64, uuid [16]byte) bool
	Send   func(pid int32, sig syscall.Signal) error
	AskApp func(pid int32, bundle string) bool
}

type Outcome struct {
	Lead   int32
	Failed int
	Why    error
}

func (q Quitter) May(p Proc) error {
	switch {
	case p.PID == q.Self:
		return ErrItself
	case p.UID != q.UID:
		return ErrNotYours
	case EndsSession(p):
		return ErrProtected
	case p.Start != 0 && !q.Same(p.PID, p.Start, p.UUID):
		return ErrGone
	}
	return nil
}

func RootsFirst(ps []Proc) {
	roots := 0
	for i := range ps {
		parent := ps[i].PPID
		if slices.ContainsFunc(ps, func(p Proc) bool { return p.PID == parent }) {
			continue
		}
		ps[roots], ps[i] = ps[i], ps[roots]
		roots++
	}
}

func (q Quitter) Quit(targets []Proc, force bool) Outcome {
	ps := slices.Clone(targets)
	RootsFirst(ps)
	var out Outcome
	if !force {
		for _, p := range ps {
			if p.Bundle != "" && q.May(p) == nil && q.AskApp(p.PID, p.Bundle) {
				out.Lead = p.PID
				return out
			}
		}
	}
	sig := syscall.SIGTERM
	if force {
		sig = syscall.SIGKILL
	}
	for _, p := range ps {
		err := q.May(p)
		if err == nil {
			if sendErr := q.Send(p.PID, sig); sendErr != nil {
				err = fmt.Errorf("%w: %w", ErrFailed, sendErr)
			}
		}
		if err == nil && out.Lead == 0 {
			out.Lead = p.PID
		}
		if err != nil && !errors.Is(err, ErrGone) {
			out.Failed++
			out.Why = err
		}
	}
	return out
}
