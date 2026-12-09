package main

import (
	"context"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"time"

	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"
	"github.com/fpcMotif/nanokeep/internal/procs"
)

const sampleEvery = 2 * time.Second

func benchSort(rows []procs.Proc, uid uint32, n int, w io.Writer) (*page, error) {
	p := newPage(uid, func([]procs.Proc, bool) procs.Outcome { return procs.Outcome{} })
	p.procs.Set(rows)
	tt := ui.NewTester(p.view, 1100, 720)
	for i := range n {
		title := columns[i%len(columns)].Title
		start := time.Now()
		if err := tt.Click(title); err != nil {
			return p, fmt.Errorf("sort by %s: %w", title, err)
		}
		if _, err := fmt.Fprintf(w, "sort_ms=%.3f\n", float64(time.Since(start).Microseconds())/1000); err != nil {
			return p, fmt.Errorf("write sort time: %w", err)
		}
	}
	return p, nil
}

func sample(s *procs.Sampler) ([]procs.Proc, error) {
	raws, err := procs.Read()
	if err != nil {
		return nil, fmt.Errorf("read processes: %w", err)
	}
	return s.Update(raws, time.Now()), nil
}

func follow(ctx context.Context, c *ui.Context, p *page) {
	s := procs.NewSampler(procs.UserName)
	tick := time.NewTicker(sampleEvery)
	defer tick.Stop()
	for {
		if rows, err := sample(s); err == nil {
			c.Post(func() { p.procs.Set(rows) })
		} else {
			log.Print(err)
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
}

func run() error {
	quitter := procs.HostQuitter()
	p := newPage(quitter.UID, quitter.Quit)
	mygo.App.WhenReady(func() {
		mygo.NewWindow(mygo.WindowOptions{
			Title:     "nanokeep",
			Width:     1100,
			Height:    720,
			MinWidth:  860,
			MinHeight: 520,
			Content: ui.View(func() {
				ctx, stop := context.WithCancel(context.Background())
				ui.OnCleanup(stop)
				go follow(ctx, ui.Current(), p)
				p.view()
			}),
		})
	})
	return mygo.App.Run()
}

func main() {
	flags := flag.NewFlagSet("nanokeep", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	sorts := flags.Int("bench-sort", 0, "run N sorts and print sort_ms per sort")
	_ = flags.Parse(os.Args[1:])
	if *sorts > 0 {
		rows, err := sample(procs.NewSampler(procs.UserName))
		if err == nil {
			_, err = benchSort(rows, uint32(os.Getuid()), *sorts, os.Stdout)
		}
		if err != nil {
			log.Fatal(err)
		}
		return
	}
	if err := run(); err != nil {
		log.Fatal(err)
	}
}
