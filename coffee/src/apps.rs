use std::cmp::Ordering;
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;

use crate::plist;
use crate::walk;

const CPU_ARM64: u32 = 0x0100_000c;
const CPU_X86_64: u32 = 0x0100_0007;
const MH_MAGIC_64: u32 = 0xfeed_facf;
const FAT_MAGIC: u32 = 0xcafe_babe;
const FAT_MAGIC_64: u32 = 0xcafe_babf;
const FAT_ARCH_SIZE: usize = 20;
const FAT_ARCH_64_SIZE: usize = 32;
const FAT_HEADER_SIZE: usize = 8;
const MAX_FAT_ARCHS: usize = 16;
const HEADER_READ: usize = 512;
const FOLDER_DEPTH: u8 = 1;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Kind {
    Unknown,
    Apple,
    Intel,
    Universal,
}

impl Kind {
    pub fn title(self) -> &'static str {
        match self {
            Kind::Unknown => "–",
            Kind::Apple => "Apple silicon",
            Kind::Intel => "Intel",
            Kind::Universal => "Universal",
        }
    }
}

pub fn kind_of(h: &[u8]) -> Kind {
    if h.len() < FAT_HEADER_SIZE {
        return Kind::Unknown;
    }
    if u32::from_le_bytes([h[0], h[1], h[2], h[3]]) == MH_MAGIC_64 {
        let cpu = u32::from_le_bytes([h[4], h[5], h[6], h[7]]);
        return arch_kind(cpu == CPU_ARM64, cpu == CPU_X86_64);
    }
    let be = u32::from_be_bytes([h[0], h[1], h[2], h[3]]);
    if be != FAT_MAGIC && be != FAT_MAGIC_64 {
        return Kind::Unknown;
    }
    let n = u32::from_be_bytes([h[4], h[5], h[6], h[7]]) as usize;
    let step = if be == FAT_MAGIC_64 {
        FAT_ARCH_64_SIZE
    } else {
        FAT_ARCH_SIZE
    };
    let mut arm = false;
    let mut x86 = false;
    for i in 0..n.min(MAX_FAT_ARCHS) {
        let off = FAT_HEADER_SIZE + i * step;
        if off + 4 > h.len() {
            break;
        }
        let cpu = u32::from_be_bytes([h[off], h[off + 1], h[off + 2], h[off + 3]]);
        arm |= cpu == CPU_ARM64;
        x86 |= cpu == CPU_X86_64;
    }
    arch_kind(arm, x86)
}

fn arch_kind(arm: bool, x86: bool) -> Kind {
    if arm && x86 {
        Kind::Universal
    } else if arm {
        Kind::Apple
    } else if x86 {
        Kind::Intel
    } else {
        Kind::Unknown
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AppSort {
    Name,
    Version,
    Size,
    Kind,
    Opened,
    Source,
}

impl AppSort {
    pub const ALL: [AppSort; 6] = [
        AppSort::Name,
        AppSort::Version,
        AppSort::Size,
        AppSort::Kind,
        AppSort::Opened,
        AppSort::Source,
    ];

    pub fn id(self) -> &'static str {
        match self {
            AppSort::Name => "name",
            AppSort::Version => "version",
            AppSort::Size => "size",
            AppSort::Kind => "kind",
            AppSort::Opened => "opened",
            AppSort::Source => "source",
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            AppSort::Name => "Name",
            AppSort::Version => "Version",
            AppSort::Size => "Size",
            AppSort::Kind => "Kind",
            AppSort::Opened => "Last Opened",
            AppSort::Source => "Source",
        }
    }

    pub fn ascends_first(self) -> bool {
        matches!(self, AppSort::Name | AppSort::Version | AppSort::Kind)
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AppInfo {
    pub path: PathBuf,
    pub name: String,
    pub version: String,
    pub kind: Kind,
    pub app_store: bool,
    pub last_opened: i64,
    pub size: walk::Size,
    pub measured: bool,
}

pub fn app_name(bundle: &str) -> &str {
    let base = Path::new(bundle)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("");
    base.strip_suffix(".app").unwrap_or(base)
}

pub fn default_app_dirs(home: &Path) -> Vec<PathBuf> {
    vec![PathBuf::from("/Applications"), home.join("Applications")]
}

pub fn list_apps(dirs: &[PathBuf]) -> Vec<AppInfo> {
    let mut apps = Vec::new();
    for dir in dirs {
        list_dir(dir, FOLDER_DEPTH, &mut apps);
    }
    apps.sort_by(|a, b| cmp_ascii_ignore_case(&a.name, &b.name));
    apps
}

fn list_dir(dir: &Path, depth: u8, out: &mut Vec<AppInfo>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let Ok(ft) = entry.file_type() else {
            continue;
        };
        if !ft.is_dir() {
            continue;
        }
        let file_name = entry.file_name();
        let Some(name) = file_name.to_str() else {
            continue;
        };
        if name.is_empty() || name.starts_with('.') {
            continue;
        }
        let path = entry.path();
        if name.ends_with(".app") {
            out.push(read_app(path));
        } else if depth > 0 {
            list_dir(&path, depth - 1, out);
        }
    }
}

fn read_app(path: PathBuf) -> AppInfo {
    let plist_path = path.join("Contents/Info.plist");
    let data = plist::read_file(&plist_path).unwrap_or_default();
    let name = first_string(&data, &["CFBundleDisplayName", "CFBundleName"])
        .unwrap_or_else(|| app_name(&path.to_string_lossy()).to_owned());
    let version =
        first_string(&data, &["CFBundleShortVersionString", "CFBundleVersion"]).unwrap_or_default();
    let kind = plist::string(&data, "CFBundleExecutable")
        .filter(|exe| !exe.is_empty())
        .map(|exe| read_kind(&path.join("Contents/MacOS").join(exe)))
        .unwrap_or(Kind::Unknown);
    let app_store = path.join("Contents/_MASReceipt/receipt").exists();
    AppInfo {
        path,
        name,
        version,
        kind,
        app_store,
        last_opened: 0,
        size: walk::Size::default(),
        measured: false,
    }
}

pub fn measure_apps(paths: &[PathBuf], cancel: &AtomicBool) -> Vec<walk::Size> {
    let mut out = vec![walk::Size::default(); paths.len()];
    let mut pool = walk::Pool::new(paths, &mut out, cancel);
    pool.run();
    out
}

pub fn order_apps(
    apps: &[AppInfo],
    query: &str,
    sort: AppSort,
    reversed: bool,
    ledger: Option<&crate::usage::Ledger>,
    now: i64,
) -> Vec<usize> {
    let q = query.trim_matches(' ');
    let mut rows = Vec::with_capacity(apps.len());
    for (i, info) in apps.iter().enumerate() {
        let rank = if q.is_empty() {
            0
        } else {
            let Some(score) = crate::fuzzy::score(q, &info.name) else {
                continue;
            };
            let boost = ledger.map_or(0, |l| l.boost(&info.path.to_string_lossy(), now));
            score.saturating_add(boost)
        };
        rows.push((i, rank));
    }
    rows.sort_by(|&(xi, xr), &(yi, yr)| {
        if xr != yr {
            return yr.cmp(&xr);
        }
        let p = &apps[xi];
        let q2 = &apps[yi];
        let ord = match sort {
            AppSort::Name => cmp_ascii_ignore_case(&p.name, &q2.name),
            AppSort::Version => p.version.as_bytes().cmp(q2.version.as_bytes()),
            AppSort::Size => q2.size.bytes.cmp(&p.size.bytes),
            AppSort::Kind => (p.kind as u8).cmp(&(q2.kind as u8)),
            AppSort::Opened => q2.last_opened.cmp(&p.last_opened),
            AppSort::Source => q2.app_store.cmp(&p.app_store),
        };
        if ord == Ordering::Equal {
            return cmp_ascii_ignore_case(&p.name, &q2.name);
        }
        if reversed { ord.reverse() } else { ord }
    });
    rows.into_iter().map(|(i, _)| i).collect()
}

fn cmp_ascii_ignore_case(a: &str, b: &str) -> Ordering {
    a.bytes()
        .map(|c| c.to_ascii_lowercase())
        .cmp(b.bytes().map(|c| c.to_ascii_lowercase()))
}

fn first_string(data: &[u8], keys: &[&str]) -> Option<String> {
    for &key in keys {
        if let Some(s) = plist::string(data, key)
            && !s.is_empty()
        {
            return Some(s);
        }
    }
    None
}

fn read_kind(exe: &Path) -> Kind {
    let Ok(mut file) = File::open(exe) else {
        return Kind::Unknown;
    };
    let mut buf = [0u8; HEADER_READ];
    let Ok(n) = file.read(&mut buf) else {
        return Kind::Unknown;
    };
    if n == 0 {
        return Kind::Unknown;
    }
    kind_of(&buf[..n])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn header64(cpu: u32) -> [u8; 32] {
        let mut h = [0u8; 32];
        h[0..4].copy_from_slice(&MH_MAGIC_64.to_le_bytes());
        h[4..8].copy_from_slice(&cpu.to_le_bytes());
        h
    }

    fn fat_header(magic: u32, step: usize, cpus: &[u32]) -> [u8; 128] {
        let mut h = [0u8; 128];
        h[0..4].copy_from_slice(&magic.to_be_bytes());
        h[4..8].copy_from_slice(&(cpus.len() as u32).to_be_bytes());
        for (i, &cpu) in cpus.iter().enumerate() {
            let off = FAT_HEADER_SIZE + i * step;
            h[off..off + 4].copy_from_slice(&cpu.to_be_bytes());
        }
        h
    }

    #[test]
    fn kind_of_identifies_macho_and_fat_headers() {
        assert_eq!(kind_of(&header64(CPU_ARM64)), Kind::Apple);
        assert_eq!(kind_of(&header64(CPU_X86_64)), Kind::Intel);
        assert_eq!(
            kind_of(&fat_header(
                FAT_MAGIC,
                FAT_ARCH_SIZE,
                &[CPU_X86_64, CPU_ARM64]
            )),
            Kind::Universal
        );
        assert_eq!(
            kind_of(&fat_header(FAT_MAGIC_64, FAT_ARCH_64_SIZE, &[CPU_ARM64])),
            Kind::Apple
        );
        assert_eq!(
            kind_of(&fat_header(
                FAT_MAGIC_64,
                FAT_ARCH_64_SIZE,
                &[CPU_ARM64, CPU_X86_64]
            )),
            Kind::Universal
        );
        assert_eq!(kind_of(b"#!/bin/sh\n"), Kind::Unknown);
        assert_eq!(kind_of(&[]), Kind::Unknown);
        assert_eq!(kind_of(&[0; 7]), Kind::Unknown);
    }

    #[test]
    fn app_name_strips_bundle_extension() {
        assert_eq!(app_name("/Applications/Safari.app"), "Safari");
        assert_eq!(
            app_name("/Applications/Utilities/Terminal.app/"),
            "Terminal"
        );
        assert_eq!(app_name("Notes.app"), "Notes");
        assert_eq!(app_name("/usr/bin/true"), "true");
        assert_eq!(app_name("/"), "");
        assert_eq!(app_name(""), "");
    }
}
