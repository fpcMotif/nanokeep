package main

import (
	"regexp"
	"strings"
	"testing"
)

func TestBenchSortPrintsOneTimePerSort(t *testing.T) {
	var out strings.Builder
	p, err := benchSort(fixture(), me, 10, &out)
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	line := regexp.MustCompile(`^sort_ms=[0-9]+\.[0-9]+$`)
	if len(lines) != 10 {
		t.Fatalf("%d lines, want 10:\n%s", len(lines), out.String())
	}
	for _, l := range lines {
		if !line.MatchString(l) {
			t.Errorf("line %q", l)
		}
	}
	if got := p.order.Peek().Column; got != columns[9%len(columns)].ID {
		t.Errorf("last sort %q, want the tenth click's column", got)
	}
}
