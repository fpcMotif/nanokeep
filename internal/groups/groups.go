package groups

import (
	"cmp"
	"path"
	"slices"
	"strconv"
	"strings"

	"github.com/fpcMotif/nanokeep/internal/procs"
)

type Show int

const (
	All Show = iota
	Apps
	Mine
	System
)

type Sort int

const (
	Name Sort = iota
	CPU
	Memory
	Threads
	Disk
	Time
	PID
	User
)

var sortNames = [...]string{"name", "cpu", "memory", "threads", "disk", "time", "pid", "user"}

func (s Sort) String() string { return sortNames[s] }

func SortNamed(id string) (Sort, bool) {
	i := slices.Index(sortNames[:], id)
	return Sort(max(i, 0)), i >= 0
}

type Options struct {
	Show     Show
	Sort     Sort
	Reversed bool
	Query    string
	UID      uint32
}

type Group struct {
	Key     string
	Name    string
	Bundle  string
	User    string
	PID     int32
	Members []*procs.Proc
	CPU     float64
	Memory  uint64
	Threads int32
	Disk    float64
	TimeNs  uint64
	Known   bool
	Rank    int
}

type Row struct {
	Key   string
	Group *Group
	Proc  *procs.Proc
}

type Table struct {
	Groups []Group
	Rows   []Row
	Shown  int
}

func AppName(bundle string) string {
	return strings.TrimSuffix(path.Base(bundle), ".app")
}

func keyOf(p *procs.Proc) string {
	if p.Bundle != "" {
		return p.Bundle
	}
	return p.Name
}

func shown(p *procs.Proc, o Options) bool {
	switch o.Show {
	case Apps:
		return p.Bundle != ""
	case Mine:
		return p.UID == o.UID
	case System:
		return p.UID != o.UID
	}
	return true
}

func match(p *procs.Proc, query string) (int, bool) {
	byName, named := Score(query, p.Name)
	if p.Bundle == "" {
		return byName, named
	}
	byApp, app := Score(query, AppName(p.Bundle))
	switch {
	case named && app:
		return max(byName, byApp), true
	case named:
		return byName, true
	}
	return byApp, app
}

type picked struct {
	p    *procs.Proc
	key  string
	rank int
}

func Build(items []procs.Proc, o Options, expanded map[string]bool) Table {
	query := strings.Trim(o.Query, " ")
	var chosen []picked
	for i := range items {
		p := &items[i]
		if !shown(p, o) {
			continue
		}
		rank := 0
		if query != "" {
			r, ok := match(p, query)
			if !ok {
				continue
			}
			rank = r
		}
		chosen = append(chosen, picked{p: p, key: keyOf(p), rank: rank})
	}
	slices.SortStableFunc(chosen, func(a, b picked) int {
		if c := strings.Compare(a.key, b.key); c != 0 {
			return c
		}
		if o.Sort == CPU && a.p.CPU != b.p.CPU {
			return cmp.Compare(b.p.CPU, a.p.CPU)
		}
		return cmp.Compare(b.p.Memory, a.p.Memory)
	})
	t := Table{Shown: len(chosen)}
	for _, c := range chosen {
		p := c.p
		if len(t.Groups) == 0 || t.Groups[len(t.Groups)-1].Key != c.key {
			name := p.Name
			if p.Bundle != "" {
				name = AppName(p.Bundle)
			}
			t.Groups = append(t.Groups, Group{Key: c.key, Name: name, Bundle: p.Bundle, User: p.User, PID: p.PID, Rank: c.rank})
		}
		g := &t.Groups[len(t.Groups)-1]
		g.Members = append(g.Members, p)
		g.CPU += p.CPU
		g.Memory += p.Memory
		g.Threads += p.Threads
		g.Disk += p.DiskRate
		g.TimeNs += p.CPUTimeNs
		g.Known = g.Known || p.Known
		g.PID = min(g.PID, p.PID)
		g.Rank = max(g.Rank, c.rank)
	}
	slices.SortStableFunc(t.Groups, func(a, b Group) int { return compareGroups(o, a, b) })
	for gi := range t.Groups {
		g := &t.Groups[gi]
		t.Rows = append(t.Rows, Row{Key: "group-" + g.Key, Group: g})
		if len(g.Members) < 2 || !expanded[g.Key] {
			continue
		}
		for _, m := range g.Members {
			t.Rows = append(t.Rows, Row{Key: "pid-" + strconv.Itoa(int(m.PID)), Group: g, Proc: m})
		}
	}
	return t
}

func foldCompare(a, b string) int {
	for i := range min(len(a), len(b)) {
		if c := cmp.Compare(lower(a[i]), lower(b[i])); c != 0 {
			return c
		}
	}
	return cmp.Compare(len(a), len(b))
}

func compareGroups(o Options, a, b Group) int {
	if a.Rank != b.Rank {
		return cmp.Compare(b.Rank, a.Rank)
	}
	var ord int
	switch o.Sort {
	case Name:
		ord = foldCompare(a.Name, b.Name)
	case User:
		ord = foldCompare(a.User, b.User)
	case CPU:
		ord = cmp.Compare(a.CPU, b.CPU)
	case Memory:
		ord = cmp.Compare(a.Memory, b.Memory)
	case Threads:
		ord = cmp.Compare(a.Threads, b.Threads)
	case Disk:
		ord = cmp.Compare(a.Disk, b.Disk)
	case Time:
		ord = cmp.Compare(a.TimeNs, b.TimeNs)
	case PID:
		ord = cmp.Compare(a.PID, b.PID)
	}
	if ord == 0 {
		return foldCompare(a.Name, b.Name)
	}
	text := o.Sort == Name || o.Sort == User || o.Sort == PID
	if text == o.Reversed {
		return -ord
	}
	return ord
}
