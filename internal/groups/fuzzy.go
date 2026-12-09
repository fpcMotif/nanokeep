package groups

import "strings"

const (
	maxQuery            = 32
	maxText             = 128
	maxTypos            = 2
	unreached           = -(1 << 28)
	unmatched           = unreached / 2
	perChar             = 16
	wordBonus           = 10
	camelBonus          = 7
	runBonus            = 4
	gapStart            = 1
	typoCost            = 40
	charsPerLengthPoint = 8
	wordStarts          = " -_./()[]:"
)

type scores [maxTypos + 1][maxQuery + 1]int

func lower(c byte) byte {
	if 'A' <= c && c <= 'Z' {
		return c + 'a' - 'A'
	}
	return c
}

func bonus(text string, j int) int {
	if j == 0 {
		return wordBonus
	}
	prev := text[j-1]
	if strings.IndexByte(wordStarts, prev) >= 0 {
		return wordBonus
	}
	if 'a' <= prev && prev <= 'z' && 'A' <= text[j] && text[j] <= 'Z' {
		return camelBonus
	}
	return 0
}

func lettersMissing(query, text string) int {
	var have [256]bool
	for i := range len(text) {
		have[lower(text[i])] = true
	}
	missing := 0
	for i := range len(query) {
		if !have[lower(query[i])] {
			missing++
		}
	}
	return missing
}

func skipTypos(best *scores, typos, q int) {
	for s := 1; s <= typos; s++ {
		for i := 1; i <= q; i++ {
			best[s][i] = max(best[s][i], best[s-1][i-1]-typoCost)
		}
	}
}

func fill(v int) scores {
	var out scores
	for s := range out {
		for i := range out[s] {
			out[s][i] = v
		}
	}
	return out
}

func Score(queryIn, textIn string) (int, bool) {
	if queryIn == "" {
		return 0, true
	}
	query := queryIn[:min(len(queryIn), maxQuery)]
	text := textIn[:min(len(textIn), maxText)]
	typos := min((len(query)-1)/4, maxTypos)
	if text == "" || lettersMissing(query, text) > typos {
		return 0, false
	}
	q := len(query)
	endingHere := fill(unreached)
	var runStartBonus scores
	best := fill(unreached)
	for s := 0; s <= typos; s++ {
		best[s][0] = 0
	}
	skipTypos(&best, typos, q)
	for j := range len(text) {
		c := lower(text[j])
		b := bonus(text, j)
		for s := 0; s <= typos; s++ {
			for i := q; i > 0; i-- {
				if lower(query[i-1]) != c {
					endingHere[s][i] = unreached
					continue
				}
				firstLetter, cost := 1, gapStart
				if i == 1 {
					firstLetter, cost = 2, 0
				}
				jump := best[s][i-1] - cost + b*firstLetter
				kept := max(runStartBonus[s][i-1], b)
				stay := endingHere[s][i-1] + max(runBonus, kept)
				if stay >= jump {
					endingHere[s][i] = stay + perChar
					runStartBonus[s][i] = kept
				} else {
					endingHere[s][i] = jump + perChar
					runStartBonus[s][i] = b
				}
				best[s][i] = max(best[s][i], endingHere[s][i])
			}
		}
		skipTypos(&best, typos, q)
		for s := 0; s <= typos; s++ {
			for i := 1; i < q; i++ {
				best[s][i]--
			}
		}
	}
	matched := unreached
	for s := 0; s <= typos; s++ {
		matched = max(matched, best[s][q])
	}
	if matched <= unmatched {
		return 0, false
	}
	return matched - len(textIn)/charsPerLengthPoint, true
}
