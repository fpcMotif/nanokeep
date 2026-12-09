package main

import (
	"fmt"
	"maps"
	"strconv"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	"github.com/fpcMotif/nanokeep/internal/groups"
	"github.com/fpcMotif/nanokeep/internal/procs"
)

const (
	noSelection = "the process"
	dash        = "–"
	quitMessage = "An app is asked to quit, as Quit in its menu does. Other processes get a terminate signal and can lose unsaved work."
	killMessage = "It stops at once. Unsaved changes are lost."
	bigMemory   = 1_000_000_000
)

var columns = []ui.TableColumn{
	{Title: "Name", ID: groups.Name.String(), MinWidth: 160, Sortable: true},
	{Title: "% CPU", ID: groups.CPU.String(), Width: 64, Align: s.End, Sortable: true},
	{Title: "Memory", ID: groups.Memory.String(), Width: 96, Align: s.End, Sortable: true},
	{Title: "Threads", ID: groups.Threads.String(), Width: 80, Align: s.End, Sortable: true},
	{Title: "Disk", ID: groups.Disk.String(), Width: 84, Align: s.End, Sortable: true},
	{Title: "CPU Time", ID: groups.Time.String(), Width: 84, Align: s.End, Sortable: true},
	{Title: "PID", ID: groups.PID.String(), Width: 60, Align: s.End, Sortable: true},
	{Title: "User", ID: groups.User.String(), Width: 96, Sortable: true},
}

var (
	pageStyle  = s.Of(s.Width(s.Fill), s.Height(s.Fill))
	barStyle   = s.Of(s.Width(s.Fill), s.Align(s.Center), s.Gap(10), s.Padding(12, 16))
	titleStyle = s.Of(s.FontSize(17), s.FontWeight(s.Bold))
	mutedStyle = s.Of(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
	cellStyle  = s.Of(s.NoWrap(true), s.FontSize(12))
	numStyle   = s.Of(s.NoWrap(true), s.FontSize(12), s.FontFeatures("tnum"))
	nameStyle  = s.Of(s.Align(s.Center), s.Gap(6))
)

type page struct {
	uid      uint32
	quit     func([]procs.Proc, bool) procs.Outcome
	procs    *ui.Signal[[]procs.Proc]
	query    *ui.Signal[string]
	show     *ui.Signal[int]
	order    *ui.Signal[ui.SortOrder]
	expanded *ui.Signal[map[string]bool]
	selected *ui.Signal[string]
	quitting *ui.Signal[bool]
	killing  *ui.Signal[bool]
	table    *ui.Memo[groups.Table]
}

func newPage(uid uint32, quit func([]procs.Proc, bool) procs.Outcome) *page {
	return &page{
		uid:      uid,
		quit:     quit,
		procs:    ui.NewSignalFunc[[]procs.Proc](nil, nil),
		query:    ui.NewSignal(""),
		show:     ui.NewSignal(int(groups.Mine)),
		order:    ui.NewSignal(ui.SortOrder{Column: groups.Memory.String()}),
		expanded: ui.NewSignalFunc(map[string]bool{}, nil),
		selected: ui.NewSignal(""),
		quitting: ui.NewSignal(false),
		killing:  ui.NewSignal(false),
	}
}

func (p *page) build() groups.Table {
	order := p.order.Get()
	sort, _ := groups.SortNamed(order.Column)
	return groups.Build(p.procs.Get(), groups.Options{
		Show:     groups.Show(p.show.Get()),
		Sort:     sort,
		Reversed: order.Descending,
		Query:    p.query.Get(),
		UID:      p.uid,
	}, p.expanded.Get())
}

func (p *page) targets() ([]procs.Proc, string) {
	key := p.selected.Get()
	if key == "" {
		return nil, noSelection
	}
	for _, r := range p.table.Get().Rows {
		if r.Key != key {
			continue
		}
		if r.Proc != nil {
			return []procs.Proc{*r.Proc}, r.Proc.Name
		}
		out := make([]procs.Proc, len(r.Group.Members))
		for i, m := range r.Group.Members {
			out[i] = *m
		}
		return out, r.Group.Name
	}
	return nil, noSelection
}

func (p *page) title(force bool) string {
	targets, name := p.targets()
	verb := "Quit"
	if force {
		verb = "Force quit"
	}
	if len(targets) > 1 {
		return fmt.Sprintf("%s %s (%d processes)?", verb, name, len(targets))
	}
	return fmt.Sprintf("%s %s?", verb, name)
}

func (p *page) confirm(c *ui.Context, force bool) {
	targets, name := p.targets()
	p.selected.Set("")
	if len(targets) == 0 {
		return
	}
	out := p.quit(targets, force)
	switch {
	case out.Failed == 1 && len(targets) == 1:
		c.Toast(fmt.Sprintf("Couldn't quit %s: %v.", name, out.Why))
	case out.Failed > 0:
		c.Toast(fmt.Sprintf("Couldn't quit %d of %d: %v.", out.Failed, len(targets), out.Why))
	case force:
		c.Toast("Force quit " + name)
	default:
		c.Toast("Asked to quit " + name)
	}
}

func (p *page) toggle(key string) {
	next := maps.Clone(p.expanded.Peek())
	if next[key] {
		delete(next, key)
	} else {
		next[key] = true
	}
	p.expanded.Set(next)
}

func (p *page) nameCell(r groups.Row) {
	g := r.Group
	ui.Row().Style(nameStyle).Children(func() {
		switch {
		case r.Proc != nil:
			ui.Spacer().Style(s.Width(32), s.Grow(0))
		case len(g.Members) > 1:
			open := p.expanded.Peek()[g.Key]
			glyph, verb := "▸", "Expand "
			if open {
				glyph, verb = "▾", "Collapse "
			}
			ui.Button(glyph).Label(verb + g.Name).Style(s.Width(18)).OnClick(func() { p.toggle(g.Key) })
		default:
			ui.Spacer().Style(s.Width(18), s.Grow(0))
		}
		if r.Proc == nil {
			ui.Text(g.Name).Style(cellStyle)
			if len(g.Members) > 1 {
				ui.Badge(strconv.Itoa(len(g.Members)))
			}
			return
		}
		text := ui.Text(r.Proc.Name).Style(cellStyle)
		if r.Proc.UID != p.uid {
			text.Style(s.TextColor(s.Palette.TextMuted))
		}
	})
}

func (p *page) cell(r groups.Row, col int) {
	if col == 0 {
		p.nameCell(r)
		return
	}
	g := r.Group
	known, cpu, mem, threads, disk, t, pid, user := g.Known, g.CPU, g.Memory, g.Threads, g.Disk, g.TimeNs, g.PID, g.User
	if x := r.Proc; x != nil {
		known, cpu, mem, threads, disk, t, pid, user = x.Known, x.CPU, x.Memory, x.Threads, x.DiskRate, x.CPUTimeNs, x.PID, x.User
	}
	text, muted, warn := dash, false, false
	switch groups.Sort(col) {
	case groups.CPU:
		if known {
			text = fmt.Sprintf("%.1f", cpu)
		}
	case groups.Memory:
		if known {
			text, warn = procs.Bytes(mem), mem > bigMemory
		}
	case groups.Threads:
		if known {
			text = strconv.Itoa(int(threads))
		}
	case groups.Disk:
		muted = true
		switch {
		case known && disk >= 1:
			text = procs.Bytes(uint64(disk)) + "/s"
		case known:
			text = "0"
		}
	case groups.Time:
		if known {
			text = procs.Duration(t)
		}
	case groups.PID:
		text, muted = strconv.Itoa(int(pid)), true
	case groups.User:
		text, muted = user, true
	}
	el := ui.Text(text).Style(numStyle)
	switch {
	case warn:
		el.Style(s.TextColor(s.Palette.Warning))
	case muted:
		el.Style(s.TextColor(s.Palette.TextMuted))
	}
}

func (p *page) view() {
	c := ui.Current()
	p.table = ui.NewMemoFunc(p.build, nil)
	none := func() bool { return p.selected.Get() == "" }
	ui.Column().Style(pageStyle).Children(func() {
		ui.Row().Style(barStyle).Children(func() {
			ui.Column().Children(func() {
				ui.Text("Processes").Style(titleStyle)
				ui.Text(func() string {
					t := p.table.Get()
					return fmt.Sprintf("%d shown in %d groups · %d in all", t.Shown, len(t.Groups), len(p.procs.Get()))
				}).Style(mutedStyle)
			})
			ui.Spacer()
			ui.SearchField(p.query).Label("Search processes").Style(s.Width(160))
			ui.Segmented(p.show, "All", "Apps", "Mine", "System").Label("Show")
			ui.Button("Quit").Disabled(none).OnClick(func() { p.quitting.Set(true) })
			ui.Button("Force Quit").Disabled(none).Style(s.TextColor(s.Palette.Danger)).OnClick(func() { p.killing.Set(true) })
		})
		ui.Table(func() []groups.Row { return p.table.Get().Rows }, func(r groups.Row) string { return r.Key }, columns, p.cell).
			Sort(p.order).
			Select(p.selected).
			RowLabel(func(r groups.Row) string { return r.Key }).
			Label("Processes").
			Style(s.Grow(1))
		ui.Row().Style(barStyle).Children(func() {
			ui.Text(func() string {
				return fmt.Sprintf("%d of %d processes", p.table.Get().Shown, len(p.procs.Get()))
			}).Style(mutedStyle)
		})
	})
	ui.AlertDialog(p.quitting, func() string { return p.title(false) }, quitMessage,
		ui.AlertButton{Label: "Cancel"},
		ui.AlertButton{Label: "Quit", OnClick: func() { p.confirm(c, false) }},
	)
	ui.AlertDialog(p.killing, func() string { return p.title(true) }, killMessage,
		ui.AlertButton{Label: "Cancel"},
		ui.AlertButton{Label: "Force Quit", Destructive: true, OnClick: func() { p.confirm(c, true) }},
	)
}
