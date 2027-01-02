const MAX_QUERY: usize = 32;
const MAX_TEXT: usize = 128;
const MAX_TYPOS: usize = 2;
const UNREACHED: i32 = -(1 << 28);
const UNMATCHED: i32 = UNREACHED / 2;

const PER_CHAR: i32 = 16;
const WORD_BONUS: i32 = 10;
const CAMEL_BONUS: i32 = 7;
const RUN_BONUS: i32 = 4;
const GAP_START: i32 = 1;
const TYPO_COST: i32 = 40;
const CHARS_PER_LENGTH_POINT: usize = 8;

type Scores = [[i32; MAX_QUERY + 1]; MAX_TYPOS + 1];

fn bonus(text: &[u8], j: usize) -> i32 {
    if j == 0 {
        return WORD_BONUS;
    }
    let prev = text[j - 1];
    if b" -_./()[]:".contains(&prev) {
        return WORD_BONUS;
    }
    if prev.is_ascii_lowercase() && text[j].is_ascii_uppercase() {
        return CAMEL_BONUS;
    }
    0
}

fn letters_missing(query: &[u8], text: &[u8]) -> usize {
    let mut have = [false; 256];
    for &c in text {
        have[usize::from(c.to_ascii_lowercase())] = true;
    }
    query
        .iter()
        .filter(|&&c| !have[usize::from(c.to_ascii_lowercase())])
        .count()
}

pub fn score(query_in: &str, text_in: &str) -> Option<i32> {
    if query_in.is_empty() {
        return Some(0);
    }
    let query_bytes = query_in.as_bytes();
    let text_bytes = text_in.as_bytes();
    let query = &query_bytes[..query_bytes.len().min(MAX_QUERY)];
    let text = &text_bytes[..text_bytes.len().min(MAX_TEXT)];
    let typos = ((query.len() - 1) / 4).min(MAX_TYPOS);
    if text.is_empty() || letters_missing(query, text) > typos {
        return None;
    }

    let q = query.len();
    let mut ending_here: Scores = [[UNREACHED; MAX_QUERY + 1]; MAX_TYPOS + 1];
    let mut run_start_bonus: Scores = [[0; MAX_QUERY + 1]; MAX_TYPOS + 1];
    let mut best: Scores = [[UNREACHED; MAX_QUERY + 1]; MAX_TYPOS + 1];
    for row in best.iter_mut().take(typos + 1) {
        row[0] = 0;
    }
    skip_typos(&mut best, typos, q);

    for (j, &raw) in text.iter().enumerate() {
        let c = raw.to_ascii_lowercase();
        let b = bonus(text, j);
        for s in 0..=typos {
            for i in (1..=q).rev() {
                if query[i - 1].to_ascii_lowercase() != c {
                    ending_here[s][i] = UNREACHED;
                    continue;
                }
                let first_letter: i32 = if i == 1 { 2 } else { 1 };
                let cost: i32 = if i == 1 { 0 } else { GAP_START };
                let jump = best[s][i - 1] - cost + b * first_letter;
                let kept_bonus = run_start_bonus[s][i - 1].max(b);
                let stay = ending_here[s][i - 1] + RUN_BONUS.max(kept_bonus);
                if stay >= jump {
                    ending_here[s][i] = stay + PER_CHAR;
                    run_start_bonus[s][i] = kept_bonus;
                } else {
                    ending_here[s][i] = jump + PER_CHAR;
                    run_start_bonus[s][i] = b;
                }
                best[s][i] = best[s][i].max(ending_here[s][i]);
            }
        }
        skip_typos(&mut best, typos, q);
        for row in best.iter_mut().take(typos + 1) {
            for cell in row.iter_mut().take(q).skip(1) {
                *cell = cell.saturating_sub(1);
            }
        }
    }

    let mut matched = UNREACHED;
    for row in best.iter().take(typos + 1) {
        matched = matched.max(row[q]);
    }
    if matched <= UNMATCHED {
        return None;
    }
    Some(matched - (text_in.len() / CHARS_PER_LENGTH_POINT) as i32)
}

fn skip_typos(best: &mut Scores, typos: usize, q: usize) {
    for s in 1..=typos {
        for i in 1..=q {
            best[s][i] = best[s][i].max(best[s - 1][i - 1] - TYPO_COST);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::score;

    fn expect_ranked(query: &str, best_first: &[&str]) {
        for (i, &text) in best_first.iter().enumerate() {
            let s = score(query, text)
                .unwrap_or_else(|| panic!("\"{query}\" does not match \"{text}\""));
            if i == 0 {
                continue;
            }
            let prev = best_first[i - 1];
            let above = score(query, prev).expect("previous item matched");
            assert!(
                above > s,
                "\"{query}\": \"{prev}\" ({above}) should rank above \"{text}\" ({s})"
            );
        }
    }

    #[test]
    fn ranks_prefix_word_run_then_scattered() {
        expect_ranked(
            "mon",
            &["Monitor", "Activity Monitor", "Mail One", "Lemonade"],
        );
        expect_ranked("act", &["Activity Monitor", "Contacts", "Raycast"]);
        expect_ranked("vsc", &["Visual Studio Code", "Movies Scanner"]);
        expect_ranked(
            "chrome",
            &["Chrome", "Google Chrome", "Google Chrome Helper (Renderer)"],
        );
    }

    #[test]
    fn ignores_case_and_matches_camel_case_word_starts() {
        assert!(score("SAFARI", "Safari").is_some());
        expect_ranked("wk", &["WebKit", "awkward"]);
    }

    #[test]
    fn tolerates_typo_in_five_or_more_chars_below_exact_match() {
        assert_eq!(score("twin", "Activity Monitor"), None);
        assert!(score("chorme", "Google Chrome").is_some());
        assert!(score("sfaari", "Safari").is_some());
        assert!(score("termnal", "Terminal").is_some());
        assert!(score("tirminal", "Terminal").is_some());
        expect_ranked("notes", &["Notes", "Nodes"]);
        assert_eq!(score("cx", "Chrome"), None);
        assert_eq!(score("xcode", "Calculator"), None);
        assert_eq!(score("chorme", "Calendar"), None);
    }

    #[test]
    fn handles_empty_query_and_empty_text() {
        assert_eq!(score("", "Finder"), Some(0));
        assert_eq!(score("a", ""), None);
    }
}
