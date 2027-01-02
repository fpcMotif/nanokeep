use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

const REPO_DEPTH: u8 = 2;

pub const GIT: &str = "/usr/bin/git";

pub const ROOTS: &[&str] = &[
    "devv",
    "Developer",
    "Projects",
    "projects",
    "code",
    "Code",
    "src",
    "work",
    "repos",
    "git",
    "GitHub",
    "github",
    "Documents/GitHub",
    ".codex/worktrees",
    ".claude/worktrees",
];

const SKIPPED: &[&str] = &[
    "node_modules",
    "target",
    "zig-out",
    "build",
    "dist",
    "vendor",
    "DerivedData",
    "Library",
    "Pods",
];

const CMD_PATH: &str = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin";

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Entry {
    pub path: PathBuf,
    pub locked: bool,
    pub prunable: bool,
    pub bare: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Found {
    pub path: PathBuf,
    pub repo: PathBuf,
}

pub fn parse_list(text: &str) -> Vec<Entry> {
    let mut out: Vec<Entry> = Vec::new();
    for line in text.split('\n') {
        if let Some(path) = line.strip_prefix("worktree ") {
            out.push(Entry {
                path: PathBuf::from(path),
                ..Default::default()
            });
            continue;
        }
        let Some(last) = out.last_mut() else {
            continue;
        };
        if line == "bare" {
            last.bare = true;
        }
        if line.starts_with("locked") {
            last.locked = true;
        }
        if line.starts_with("prunable") {
            last.prunable = true;
        }
    }
    out
}

pub fn candidates(home: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for root in ROOTS {
        let dir = home.join(root);
        collect(&mut out, &dir, REPO_DEPTH);
    }
    out
}

fn is_repo(dir: &Path) -> bool {
    fs::metadata(dir.join(".git")).is_ok()
}

fn collect(out: &mut Vec<PathBuf>, dir: &Path, depth: u8) {
    if is_repo(dir) {
        out.push(dir.to_path_buf());
    }
    if depth == 0 {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for ent in entries.flatten() {
        let Ok(file_type) = ent.file_type() else {
            continue;
        };
        if !file_type.is_dir() {
            continue;
        }
        let name = ent.file_name();
        let name = name.to_string_lossy();
        if name.is_empty() || name.starts_with('.') || is_skipped(&name) {
            continue;
        }
        collect(out, &ent.path(), depth - 1);
    }
}

fn is_skipped(name: &str) -> bool {
    SKIPPED.contains(&name) || name.ends_with("-cache") || name == ".zig-cache"
}

fn git_cmd() -> Command {
    let mut cmd = Command::new(GIT);
    cmd.env("LC_ALL", "C")
        .env("GIT_OPTIONAL_LOCKS", "0")
        .env("PATH", CMD_PATH)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    cmd
}

pub fn is_clean(path: &Path) -> bool {
    let Ok(out) = git_cmd()
        .arg("-C")
        .arg(path)
        .args(["status", "--porcelain"])
        .output()
    else {
        return false;
    };
    out.status.success() && out.stdout.iter().all(|&b| b == b' ' || b == b'\n')
}

pub fn find(home: &Path) -> Vec<Found> {
    let dirs = candidates(home);
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for dir in dirs {
        let Ok(listed) = git_cmd()
            .arg("-C")
            .arg(&dir)
            .args(["worktree", "list", "--porcelain"])
            .output()
        else {
            continue;
        };
        if !listed.status.success() {
            continue;
        }
        let text = String::from_utf8_lossy(&listed.stdout);
        let entries = parse_list(&text);
        if entries.len() <= 1 {
            continue;
        }
        let main = entries[0].path.clone();
        if !seen.insert(main.clone()) {
            continue;
        }
        for e in &entries[1..] {
            if e.locked || e.prunable || e.bare {
                continue;
            }
            if fs::metadata(&e.path).is_err() || !is_clean(&e.path) {
                continue;
            }
            out.push(Found {
                path: e.path.clone(),
                repo: main.clone(),
            });
        }
    }
    out
}

/// Removes a clean linked worktree without `--force`, leaving its branch and commits intact.
pub fn remove(repo: &Path, path: &Path) -> bool {
    git_cmd()
        .arg("-C")
        .arg(repo)
        .args(["worktree", "remove"])
        .arg(path)
        .status()
        .is_ok_and(|s| s.success())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_list_entries_and_flags() {
        let sample = "\
ignored preamble
bare
worktree /Users/me/devv/app
HEAD 1111111111111111111111111111111111111111
branch refs/heads/main

worktree /Users/me/.codex/worktrees/a
HEAD 2222222222222222222222222222222222222222
locked
detached

worktree /Users/me/.claude/worktrees/b
HEAD 3333333333333333333333333333333333333333
locked reason text
prunable gitdir file points to non-existent location

worktree /Users/me/devv/bare.git
bare

worktree /Users/me/devv/clean
HEAD 4444444444444444444444444444444444444444
branch refs/heads/topic
";
        let entries = parse_list(sample);
        assert_eq!(entries.len(), 5);
        assert_eq!(
            entries[0],
            Entry {
                path: PathBuf::from("/Users/me/devv/app"),
                locked: false,
                prunable: false,
                bare: false,
            }
        );
        assert_eq!(
            entries[1],
            Entry {
                path: PathBuf::from("/Users/me/.codex/worktrees/a"),
                locked: true,
                prunable: false,
                bare: false,
            }
        );
        assert_eq!(
            entries[2],
            Entry {
                path: PathBuf::from("/Users/me/.claude/worktrees/b"),
                locked: true,
                prunable: true,
                bare: false,
            }
        );
        assert_eq!(
            entries[3],
            Entry {
                path: PathBuf::from("/Users/me/devv/bare.git"),
                locked: false,
                prunable: false,
                bare: true,
            }
        );
        assert_eq!(
            entries[4],
            Entry {
                path: PathBuf::from("/Users/me/devv/clean"),
                locked: false,
                prunable: false,
                bare: false,
            }
        );
    }

    #[test]
    fn parse_list_empty() {
        assert!(parse_list("").is_empty());
        assert!(parse_list("HEAD abc\nbare\n").is_empty());
    }

    #[test]
    fn candidates_depth_and_skips() {
        let base = std::env::temp_dir().join(format!("nanokeep-wt-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        let good_repo = base.join("Projects/org/repo");
        let deep_repo = base.join("Projects/org/sub/too-deep");
        let skip_repo = base.join("Projects/node_modules/pkg");
        let cache_repo = base.join("Projects/foo-cache/pkg");
        let dot_repo = base.join("Projects/.hidden/pkg");
        for p in [&good_repo, &deep_repo, &skip_repo, &cache_repo, &dot_repo] {
            fs::create_dir_all(p.join(".git")).unwrap();
        }
        let found = candidates(&base);
        let _ = fs::remove_dir_all(&base);
        assert_eq!(found, vec![good_repo]);
    }
}
