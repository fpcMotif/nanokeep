package groups

import "testing"

func expectRanked(t *testing.T, query string, bestFirst ...string) {
	t.Helper()
	for i, text := range bestFirst {
		s, ok := Score(query, text)
		if !ok {
			t.Errorf("%q does not match %q", query, text)
			continue
		}
		if i == 0 {
			continue
		}
		above, _ := Score(query, bestFirst[i-1])
		if above <= s {
			t.Errorf("%q: %q (%d) should rank above %q (%d)", query, bestFirst[i-1], above, text, s)
		}
	}
}

func matches(query, text string) bool {
	_, ok := Score(query, text)
	return ok
}

func TestTheMatcherRanksPrefixThenWordStartThenRunThenScattered(t *testing.T) {
	expectRanked(t, "mon", "Monitor", "Activity Monitor", "Mail One", "Lemonade")
	expectRanked(t, "act", "Activity Monitor", "Contacts", "Raycast")
	expectRanked(t, "vsc", "Visual Studio Code", "Movies Scanner")
	expectRanked(t, "chrome", "Chrome", "Google Chrome", "Google Chrome Helper (Renderer)")
}

func TestTheMatcherIgnoresCaseAndMatchesCamelCaseWordStarts(t *testing.T) {
	if !matches("SAFARI", "Safari") {
		t.Error("SAFARI does not match Safari")
	}
	expectRanked(t, "wk", "WebKit", "awkward")
}

func TestTheMatcherToleratesATypoInLongerQueries(t *testing.T) {
	for _, c := range []struct {
		q, text string
		want    bool
	}{
		{"twin", "Activity Monitor", false},
		{"chorme", "Google Chrome", true},
		{"sfaari", "Safari", true},
		{"termnal", "Terminal", true},
		{"tirminal", "Terminal", true},
		{"cx", "Chrome", false},
		{"xcode", "Calculator", false},
		{"chorme", "Calendar", false},
	} {
		if matches(c.q, c.text) != c.want {
			t.Errorf("Score(%q, %q) matched = %v, want %v", c.q, c.text, !c.want, c.want)
		}
	}
	expectRanked(t, "notes", "Notes", "Nodes")
}

func TestTheMatcherMatchesAnEmptyQueryToEverythingAndNothingToAnEmptyText(t *testing.T) {
	if !matches("", "Finder") || matches("a", "") {
		t.Error("empty query or empty text")
	}
}
