use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

pub const MAX_NODES: usize = 1 << 16;
const WORKERS: usize = 4;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Size {
    pub bytes: u64,
    pub files: u64,
    pub newest: i64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Node {
    pub mtime: i64,
    pub bytes: u64,
    pub files: u64,
    pub newest: i64,
    pub span: u32,
    pub name_at: u32,
    pub name_len: u32,
    pub shared: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Tree {
    pub nodes: Vec<Node>,
    pub names: Vec<u8>,
}

impl Tree {
    fn name(&self, i: u32) -> &[u8] {
        let n = self.nodes[i as usize];
        let start = n.name_at as usize;
        let end = start + n.name_len as usize;
        &self.names[start..end]
    }

    fn end(&self, i: u32) -> u32 {
        i + self.nodes[i as usize].span
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Measured {
    pub size: Size,
    pub tree: Option<Tree>,
    pub listed: u32,
}

#[derive(Debug, Default)]
pub struct Cache {
    trees: HashMap<PathBuf, Tree>,
    nodes: usize,
}

impl Cache {
    pub fn get(&self, path: &Path) -> Option<&Tree> {
        self.trees.get(path)
    }

    pub fn put(&mut self, path: &Path, tree: Tree) {
        if self.nodes.saturating_add(tree.nodes.len()) > MAX_NODES || self.trees.contains_key(path)
        {
            return;
        }
        self.nodes += tree.nodes.len();
        self.trees.insert(path.to_path_buf(), tree);
    }

    pub fn nodes(&self) -> usize {
        self.nodes
    }
}

pub fn measure(path: &Path) -> Size {
    let cancel = AtomicBool::new(false);
    let mut w = platform::Walk::new(&cancel, None, 0);
    w.walk_path(path);
    w.size
}

pub fn measure_again(path: &Path, prev: Option<&Tree>, limit: u32) -> Measured {
    let cancel = AtomicBool::new(false);
    let mut w = platform::Walk::new(&cancel, prev, limit);
    w.walk_path(path);
    let tree = w.take_tree();
    Measured {
        size: w.size,
        tree,
        listed: w.listed,
    }
}

pub struct Pool<'a> {
    pub paths: &'a [PathBuf],
    pub out: &'a mut [Size],
    pub cancel: &'a AtomicBool,
    pub measured: Option<&'a AtomicU64>,
    pub listed: Option<&'a AtomicU64>,
    pub prev: &'a [Option<&'a Tree>],
    pub trees: Option<&'a mut [Option<Tree>]>,
    pub limit: u32,
}

impl<'a> Pool<'a> {
    pub fn new(paths: &'a [PathBuf], out: &'a mut [Size], cancel: &'a AtomicBool) -> Self {
        Self {
            paths,
            out,
            cancel,
            measured: None,
            listed: None,
            prev: &[],
            trees: None,
            limit: MAX_NODES as u32,
        }
    }

    pub fn run(&mut self) {
        let count = self.paths.len().min(self.out.len());
        if count == 0 {
            return;
        }
        let save_trees = self.trees.is_some();
        let limit = if save_trees { self.limit } else { 0 };
        let next = AtomicU64::new(0);
        let paths = self.paths;
        let cancel = self.cancel;
        let measured = self.measured;
        let listed = self.listed;
        let prev = self.prev;

        let worker = || -> Vec<(usize, Size, Option<Tree>)> {
            let mut results = Vec::new();
            let mut w = platform::Walk::new(cancel, None, limit);
            while !cancel.load(Ordering::Relaxed) {
                let i = next.fetch_add(1, Ordering::Relaxed) as usize;
                if i >= count {
                    break;
                }
                let p = prev.get(i).copied().flatten();
                w.reset(p);
                w.walk_path(&paths[i]);
                let size = w.size;
                let tree = if save_trees { w.take_tree() } else { None };
                if let Some(m) = measured {
                    m.fetch_add(size.bytes, Ordering::Relaxed);
                }
                if let Some(l) = listed {
                    l.fetch_add(u64::from(w.listed), Ordering::Relaxed);
                }
                results.push((i, size, tree));
            }
            results
        };

        let batches = std::thread::scope(|s| {
            let mut handles = Vec::with_capacity(WORKERS - 1);
            for _ in 0..WORKERS - 1 {
                handles.push(s.spawn(worker));
            }
            let mut all = vec![worker()];
            for h in handles {
                if let Ok(batch) = h.join() {
                    all.push(batch);
                }
            }
            all
        });

        for batch in batches {
            for (i, size, tree) in batch {
                self.out[i] = size;
                if let Some(trees) = self.trees.as_deref_mut()
                    && i < trees.len()
                {
                    trees[i] = tree;
                }
            }
        }
    }
}

#[cfg(target_os = "macos")]
mod platform {
    use std::collections::HashSet;
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;
    use std::path::Path;
    use std::sync::atomic::{AtomicBool, Ordering};

    use super::{Node, Size, Tree};

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct AttrList {
        bitmapcount: u16,
        reserved: u16,
        commonattr: u32,
        volattr: u32,
        dirattr: u32,
        fileattr: u32,
        forkattr: u32,
    }

    const ATTR_BIT_MAP_COUNT: u16 = 5;
    const ATTR_CMN_NAME: u32 = 0x0000_0001;
    const ATTR_CMN_OBJTYPE: u32 = 0x0000_0008;
    const ATTR_CMN_MODTIME: u32 = 0x0000_0400;
    const ATTR_CMN_FILEID: u32 = 0x0200_0000;
    const ATTR_CMN_RETURNED_ATTRS: u32 = 0x8000_0000;
    const ATTR_FILE_LINKCOUNT: u32 = 0x0000_0001;
    const ATTR_FILE_ALLOCSIZE: u32 = 0x0000_0004;
    const FSOPT_NOFOLLOW: u32 = 0x1;
    const FSOPT_PACK_INVAL_ATTRS: u32 = 0x8;
    const VDIR: u32 = 2;

    const BULK_LIST: AttrList = AttrList {
        bitmapcount: ATTR_BIT_MAP_COUNT,
        reserved: 0,
        commonattr: ATTR_CMN_RETURNED_ATTRS
            | ATTR_CMN_NAME
            | ATTR_CMN_OBJTYPE
            | ATTR_CMN_MODTIME
            | ATTR_CMN_FILEID,
        volattr: 0,
        dirattr: 0,
        fileattr: ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE,
        forkattr: 0,
    };

    const SINGLE_LIST: AttrList = AttrList {
        bitmapcount: ATTR_BIT_MAP_COUNT,
        reserved: 0,
        commonattr: ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME,
        volattr: 0,
        dirattr: 0,
        fileattr: ATTR_FILE_ALLOCSIZE,
        forkattr: 0,
    };

    const OFF_RETURNED_COMMON: usize = 4;
    const OFF_RETURNED_FILE: usize = 16;
    const OFF_NAME: usize = 24;
    const OFF_OBJTYPE: usize = 32;
    const OFF_MODTIME: usize = 36;
    const OFF_FILEID: usize = 52;
    const OFF_LINKCOUNT: usize = 60;
    const OFF_ALLOCSIZE: usize = 64;

    const ONE_OBJTYPE: usize = 24;
    const ONE_MODTIME: usize = 28;
    const ONE_ALLOCSIZE: usize = 44;
    const ONE_LEN: usize = 64;

    const MTIME_LEN: usize = size_of::<i64>();
    const NS_PER_S: i64 = 1_000_000_000;
    const DIR_FLAGS: libc::c_int =
        libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    const BULK_LEN: usize = 64 * 1024;
    const PATH_MAX: usize = 1024;
    const MAX_REL: usize = PATH_MAX - 256 - 8;
    const NONE: u32 = u32::MAX;

    #[repr(C, align(8))]
    struct AlignedOne([u8; ONE_LEN]);

    fn read_u32(buf: &[u8], off: usize) -> Option<u32> {
        let b = buf.get(off..off.checked_add(4)?)?;
        Some(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    fn read_i32(buf: &[u8], off: usize) -> Option<i32> {
        let b = buf.get(off..off.checked_add(4)?)?;
        Some(i32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    fn read_u64(buf: &[u8], off: usize) -> Option<u64> {
        let b = buf.get(off..off.checked_add(8)?)?;
        Some(u64::from_le_bytes([
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
        ]))
    }

    fn read_i64(buf: &[u8], off: usize) -> Option<i64> {
        let b = buf.get(off..off.checked_add(8)?)?;
        Some(i64::from_le_bytes([
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
        ]))
    }

    fn nanos(buf: &[u8], off: usize) -> Option<i64> {
        let sec = read_i64(buf, off)?;
        let nsec = read_i64(buf, off + size_of::<i64>())?;
        Some(sec.wrapping_mul(NS_PER_S).wrapping_add(nsec))
    }

    fn lasting(err: Option<i32>) -> bool {
        matches!(err, Some(libc::EACCES | libc::EPERM | libc::ENOENT))
    }

    fn last_errno() -> Option<i32> {
        std::io::Error::last_os_error().raw_os_error()
    }

    struct Frame {
        fd: libc::c_int,
        anchor: libc::c_int,
        base: usize,
        mark: usize,
        start: usize,
        end: usize,
        next: usize,
        node: u32,
        old: u32,
        old_next: u32,
        cursor: u32,
        reused: bool,
    }

    impl Frame {
        fn more(&self, prev: Option<&Tree>) -> bool {
            if self.reused {
                prev.is_some_and(|t| self.old_next < t.end(self.old))
            } else {
                self.next < self.end
            }
        }
    }

    enum ChildName {
        Root,
        Buffered { start: usize, len: usize },
        Prev { start: usize, len: usize },
    }

    struct Child {
        mtime: i64,
        old: u32,
        name: ChildName,
        mark: usize,
    }

    pub struct Walk<'a> {
        cancel: &'a AtomicBool,
        pub size: Size,
        linked: HashSet<u64>,
        buf: Vec<u64>,
        frames: Vec<Frame>,
        names: Vec<u8>,
        prev: Option<&'a Tree>,
        limit: u32,
        nodes: Vec<Node>,
        tree_names: Vec<u8>,
        pub listed: u32,
        overflow: bool,
        here: Size,
        here_shared: bool,
        rel: Vec<u8>,
    }

    impl<'a> Walk<'a> {
        pub fn new(cancel: &'a AtomicBool, prev: Option<&'a Tree>, limit: u32) -> Self {
            Self {
                cancel,
                size: Size::default(),
                linked: HashSet::new(),
                buf: Vec::new(),
                frames: Vec::new(),
                names: Vec::new(),
                prev,
                limit,
                nodes: Vec::new(),
                tree_names: Vec::new(),
                listed: 0,
                overflow: false,
                here: Size::default(),
                here_shared: false,
                rel: Vec::new(),
            }
        }

        pub fn reset(&mut self, prev: Option<&'a Tree>) {
            self.size = Size::default();
            self.linked.clear();
            self.nodes.clear();
            self.tree_names.clear();
            self.prev = prev;
            self.listed = 0;
            self.overflow = false;
        }

        pub fn walk_path(&mut self, path: &Path) {
            let Ok(cpath) = CString::new(path.as_os_str().as_bytes()) else {
                return;
            };
            let mut list = SINGLE_LIST;
            let mut buf = AlignedOne([0u8; ONE_LEN]);
            // SAFETY: `cpath` is NUL-terminated, `list` matches `SINGLE_LIST`,
            // and `buf` is 8-byte aligned with length `ONE_LEN`.
            let rc = unsafe {
                libc::getattrlist(
                    cpath.as_ptr(),
                    (&mut list as *mut AttrList).cast::<libc::c_void>(),
                    buf.0.as_mut_ptr().cast::<libc::c_void>(),
                    buf.0.len(),
                    FSOPT_NOFOLLOW | FSOPT_PACK_INVAL_ATTRS,
                )
            };
            if rc != 0 {
                return;
            }
            if let Some(sec) = read_i64(&buf.0, ONE_MODTIME) {
                self.size.newest = self.size.newest.max(sec);
            }
            if read_u32(&buf.0, ONE_OBJTYPE) == Some(VDIR) {
                // SAFETY: `cpath` is a valid NUL-terminated C string.
                let fd = unsafe { libc::open(cpath.as_ptr(), DIR_FLAGS) };
                if fd >= 0 {
                    let mtime = nanos(&buf.0, ONE_MODTIME).unwrap_or(0);
                    self.tree(fd, mtime);
                }
                return;
            }
            if read_u32(&buf.0, OFF_RETURNED_FILE).is_some_and(|f| f & ATTR_FILE_ALLOCSIZE != 0)
                && let Some(alloc) = read_i64(&buf.0, ONE_ALLOCSIZE)
            {
                self.size.bytes += alloc.max(0) as u64;
                self.size.files += 1;
            }
        }

        pub fn take_tree(&mut self) -> Option<Tree> {
            if self.limit == 0
                || self.overflow
                || self.nodes.is_empty()
                || self.cancel.load(Ordering::Relaxed)
            {
                return None;
            }
            Some(Tree {
                nodes: self.nodes.clone(),
                names: self.tree_names.clone(),
            })
        }

        fn tree(&mut self, root: libc::c_int, mtime: i64) {
            if self.buf.is_empty() {
                self.buf.resize(BULK_LEN / size_of::<u64>(), 0);
            }
            let old = self
                .prev
                .and_then(|t| if t.nodes.is_empty() { None } else { Some(0u32) })
                .unwrap_or(NONE);
            self.rel.clear();
            self.enter(
                Child {
                    mtime,
                    old,
                    name: ChildName::Root,
                    mark: 0,
                },
                root,
            );
            while let Some(child) = self.descend() {
                self.enter(child, -1);
            }
            for f in self.frames.drain(..) {
                if f.fd >= 0 {
                    // SAFETY: `f.fd` is an open directory descriptor owned by this frame.
                    unsafe {
                        libc::close(f.fd);
                    }
                }
            }
            self.names.clear();
        }

        fn enter(&mut self, c: Child, root: libc::c_int) {
            let start = self.names.len();
            let reused = c.old != NONE
                && self.prev.is_some_and(|t| {
                    let n = &t.nodes[c.old as usize];
                    !n.shared && n.mtime == c.mtime
                });
            if root < 0 {
                self.size.newest = self.size.newest.max(c.mtime.div_euclid(NS_PER_S));
            }
            let mut fd = root;
            let mut anchor = root;
            let mut base = self.rel.len();
            if root < 0 {
                let (parent_anchor, parent_base, parent_fd, parent_more) = {
                    let parent = self.frames.last().expect("parent frame exists");
                    (
                        parent.anchor,
                        parent.base,
                        parent.fd,
                        parent.more(self.prev),
                    )
                };
                if reused && self.rel.len() - parent_base <= MAX_REL {
                    anchor = parent_anchor;
                    base = parent_base;
                } else {
                    self.rel.push(0);
                    // SAFETY: `parent_anchor` is an open directory fd and `rel[parent_base..]`
                    // ends with the NUL byte pushed immediately above.
                    fd = unsafe {
                        libc::openat(
                            parent_anchor,
                            self.rel[parent_base..].as_ptr().cast::<libc::c_char>(),
                            DIR_FLAGS,
                        )
                    };
                    self.rel.pop();
                    if fd < 0 {
                        if !lasting(last_errno()) {
                            self.overflow = true;
                        }
                        self.rel.truncate(c.mark);
                        return;
                    }
                    anchor = fd;
                    if !parent_more && parent_fd >= 0 {
                        // SAFETY: parent has no remaining children to read and owns `parent_fd`.
                        unsafe {
                            libc::close(parent_fd);
                        }
                        if let Some(parent) = self.frames.last_mut() {
                            parent.fd = -1;
                        }
                    }
                }
            }
            let node = self.record(&c.name, c.mtime);
            let old_next = c.old.wrapping_add(1);
            self.frames.push(Frame {
                fd,
                anchor,
                base,
                mark: c.mark,
                start,
                end: start,
                next: start,
                node,
                old: c.old,
                old_next,
                cursor: old_next,
                reused,
            });
            self.here_shared = false;
            if reused {
                let o = self.prev.expect("reused implies prev").nodes[c.old as usize];
                self.here = Size {
                    bytes: o.bytes,
                    files: o.files,
                    newest: o.newest,
                };
                self.size.bytes += o.bytes;
                self.size.files += o.files;
                self.size.newest = self.size.newest.max(o.newest);
            } else {
                self.here = Size::default();
                self.dir(fd);
                self.listed = self.listed.saturating_add(1);
                if let Some(top) = self.frames.last_mut() {
                    top.end = self.names.len();
                }
            }
            if node != NONE {
                let n = &mut self.nodes[node as usize];
                n.bytes = self.here.bytes;
                n.files = self.here.files;
                n.newest = self.here.newest;
                n.shared = self.here_shared;
            }
        }

        fn record(&mut self, name: &ChildName, mtime: i64) -> u32 {
            if self.limit == 0 || self.overflow {
                return NONE;
            }
            if self.nodes.len() >= self.limit as usize {
                self.overflow = true;
                return NONE;
            }
            let bytes = match *name {
                ChildName::Root => &[][..],
                ChildName::Buffered { start, len } => &self.names[start..start + len],
                ChildName::Prev { start, len } => {
                    &self.prev.expect("prev name implies prev").names[start..start + len]
                }
            };
            let i = self.nodes.len() as u32;
            let name_at = self.tree_names.len() as u32;
            let name_len = bytes.len() as u32;
            self.nodes.push(Node {
                mtime,
                bytes: 0,
                files: 0,
                newest: 0,
                span: 1,
                name_at,
                name_len,
                shared: false,
            });
            self.tree_names.extend_from_slice(bytes);
            i
        }

        fn descend(&mut self) -> Option<Child> {
            while !self.frames.is_empty() && !self.cancel.load(Ordering::Relaxed) {
                let prev = self.prev;
                if !self.frames.last().unwrap().more(prev) {
                    let top = self.frames.pop().unwrap();
                    if top.node != NONE {
                        self.nodes[top.node as usize].span = (self.nodes.len() as u32) - top.node;
                    }
                    if top.fd >= 0 {
                        // SAFETY: `top.fd` is owned by the frame being popped.
                        unsafe {
                            libc::close(top.fd);
                        }
                    }
                    self.names.truncate(top.start);
                    self.rel.truncate(top.mark);
                    continue;
                }

                let mark = self.rel.len();
                let (top_base, top_anchor, top_reused, child_mtime, old, child_name) = {
                    let top = self.frames.last_mut().unwrap();
                    let top_base = top.base;
                    let top_anchor = top.anchor;
                    let top_reused = top.reused;
                    if top_reused {
                        let t = prev.expect("reused implies prev");
                        let i = top.old_next;
                        top.old_next = t.end(i);
                        let n = t.nodes[i as usize];
                        let cname = ChildName::Prev {
                            start: n.name_at as usize,
                            len: n.name_len as usize,
                        };
                        (top_base, top_anchor, top_reused, 0, i, cname)
                    } else {
                        let mtime = read_i64(&self.names, top.next).unwrap_or(0);
                        let name_start = top.next + MTIME_LEN;
                        let name_len = self.names[name_start..]
                            .iter()
                            .position(|&b| b == 0)
                            .unwrap_or(self.names.len() - name_start);
                        top.next = name_start + name_len + 1;
                        let name = &self.names[name_start..name_start + name_len];
                        let old = Self::match_child(prev, top, name);
                        let cname = ChildName::Buffered {
                            start: name_start,
                            len: name_len,
                        };
                        (top_base, top_anchor, top_reused, mtime, old, cname)
                    }
                };

                if self.rel.len() > top_base {
                    self.rel.push(b'/');
                }
                match child_name {
                    ChildName::Root => {}
                    ChildName::Buffered { start, len } => {
                        self.rel.extend_from_slice(&self.names[start..start + len]);
                    }
                    ChildName::Prev { start, len } => {
                        self.rel.extend_from_slice(
                            &prev.expect("prev name implies prev").names[start..start + len],
                        );
                    }
                }

                let mut mtime = child_mtime;
                if top_reused {
                    let mut list = SINGLE_LIST;
                    let mut buf = AlignedOne([0u8; ONE_LEN]);
                    self.rel.push(0);
                    // SAFETY: `top_anchor` is an open directory fd, `rel[top_base..]` is
                    // NUL-terminated, and `buf` is 8-byte aligned with length `ONE_LEN`.
                    let got = unsafe {
                        libc::getattrlistat(
                            top_anchor,
                            self.rel[top_base..].as_ptr().cast::<libc::c_char>(),
                            (&mut list as *mut AttrList).cast::<libc::c_void>(),
                            buf.0.as_mut_ptr().cast::<libc::c_void>(),
                            buf.0.len(),
                            u64::from(FSOPT_NOFOLLOW | FSOPT_PACK_INVAL_ATTRS),
                        )
                    };
                    self.rel.pop();
                    if got != 0 || read_u32(&buf.0, ONE_OBJTYPE) != Some(VDIR) {
                        if got != 0 && !lasting(last_errno()) {
                            self.overflow = true;
                        }
                        self.rel.truncate(mark);
                        continue;
                    }
                    mtime = nanos(&buf.0, ONE_MODTIME).unwrap_or(0);
                }

                return Some(Child {
                    mtime,
                    old,
                    name: child_name,
                    mark,
                });
            }
            None
        }

        fn match_child(prev: Option<&Tree>, top: &mut Frame, name: &[u8]) -> u32 {
            if top.old == NONE {
                return NONE;
            }
            let Some(t) = prev else {
                return NONE;
            };
            let first = top.old + 1;
            let last = t.end(top.old);
            if first >= last {
                return NONE;
            }
            let mut c = if top.cursor < last { top.cursor } else { first };
            let begin = c;
            loop {
                let after = t.end(c);
                if t.name(c) == name {
                    top.cursor = after;
                    return c;
                }
                c = if after < last { after } else { first };
                if c == begin {
                    return NONE;
                }
            }
        }

        fn dir(&mut self, fd: libc::c_int) {
            let mut list = BULK_LIST;
            let mut buf = std::mem::take(&mut self.buf);
            let buf_bytes_len = buf.len() * size_of::<u64>();
            'outer: while !self.cancel.load(Ordering::Relaxed) {
                // SAFETY: `fd` is an open directory fd, `list` matches `BULK_LIST`, and
                // `buf` is heap-allocated, 8-byte aligned, and `buf_bytes_len` bytes long.
                let n = unsafe {
                    libc::getattrlistbulk(
                        fd,
                        (&mut list as *mut AttrList).cast::<libc::c_void>(),
                        buf.as_mut_ptr().cast::<libc::c_void>(),
                        buf_bytes_len,
                        u64::from(FSOPT_PACK_INVAL_ATTRS),
                    )
                };
                if n <= 0 {
                    break;
                }
                // SAFETY: `buf` is an initialized `Vec<u64>` of length `buf_bytes_len / 8`.
                let bytes =
                    unsafe { std::slice::from_raw_parts(buf.as_ptr().cast::<u8>(), buf_bytes_len) };
                let mut off = 0usize;
                for _ in 0..n as usize {
                    let Some(entry_len) = read_u32(bytes, off).map(|l| l as usize) else {
                        break 'outer;
                    };
                    if entry_len == 0
                        || off.checked_add(entry_len).is_none_or(|e| e > buf_bytes_len)
                    {
                        break 'outer;
                    }
                    self.entry(&bytes[off..off + entry_len]);
                    off += entry_len;
                }
            }
            self.buf = buf;
        }

        fn entry(&mut self, e: &[u8]) {
            let Some(modtime_sec) = read_i64(e, OFF_MODTIME) else {
                return;
            };
            self.size.newest = self.size.newest.max(modtime_sec);
            self.here.newest = self.here.newest.max(modtime_sec);
            if read_u32(e, OFF_OBJTYPE) == Some(VDIR) {
                let (Some(rel_off), Some(name_len)) =
                    (read_i32(e, OFF_NAME), read_u32(e, OFF_NAME + 4))
                else {
                    return;
                };
                let Some(name_at) = (OFF_NAME as i64)
                    .checked_add(i64::from(rel_off))
                    .and_then(|v| usize::try_from(v).ok())
                else {
                    return;
                };
                let name_len = name_len as usize;
                let Some(name_end) = name_at.checked_add(name_len) else {
                    return;
                };
                let Some(raw) = e.get(name_at..name_end) else {
                    return;
                };
                if name_len == 0 {
                    return;
                }
                let nul = raw.iter().position(|&b| b == 0).unwrap_or(raw.len());
                let name = &raw[..nul];
                let mtime = nanos(e, OFF_MODTIME).unwrap_or(0);
                self.names.extend_from_slice(&mtime.to_le_bytes());
                self.names.extend_from_slice(name);
                self.names.push(0);
                return;
            }
            if read_u32(e, OFF_RETURNED_FILE).is_none_or(|f| f & ATTR_FILE_ALLOCSIZE == 0) {
                return;
            }
            let linkcount = read_u32(e, OFF_LINKCOUNT).unwrap_or(0);
            if linkcount > 1 {
                self.here_shared = true;
                if read_u32(e, OFF_RETURNED_COMMON).is_some_and(|c| c & ATTR_CMN_FILEID != 0)
                    && let Some(fileid) = read_u64(e, OFF_FILEID)
                    && !self.linked.insert(fileid)
                {
                    return;
                }
            }
            let Some(alloc) = read_i64(e, OFF_ALLOCSIZE) else {
                return;
            };
            let bytes = alloc.max(0) as u64;
            self.size.bytes += bytes;
            self.size.files += 1;
            self.here.bytes += bytes;
            self.here.files += 1;
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod platform {
    use std::collections::HashSet;
    use std::fs;
    use std::os::unix::ffi::OsStrExt;
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::UNIX_EPOCH;

    use super::{Node, Size, Tree};

    const NS_PER_S: i64 = 1_000_000_000;
    const NONE: u32 = u32::MAX;

    fn mtime_of(meta: &fs::Metadata) -> (i64, i64) {
        let Ok(t) = meta.modified() else {
            return (0, 0);
        };
        match t.duration_since(UNIX_EPOCH) {
            Ok(d) => {
                let sec = d.as_secs() as i64;
                let ns = sec
                    .wrapping_mul(NS_PER_S)
                    .wrapping_add(i64::from(d.subsec_nanos()));
                (sec, ns)
            }
            Err(e) => {
                let d = e.duration();
                let sec = -(d.as_secs() as i64);
                let ns = sec
                    .wrapping_mul(NS_PER_S)
                    .wrapping_sub(i64::from(d.subsec_nanos()));
                (sec, ns)
            }
        }
    }

    #[cfg(unix)]
    fn alloc_bytes(meta: &fs::Metadata) -> u64 {
        use std::os::unix::fs::MetadataExt;
        meta.blocks().saturating_mul(512)
    }

    #[cfg(not(unix))]
    fn alloc_bytes(meta: &fs::Metadata) -> u64 {
        meta.len()
    }

    #[cfg(unix)]
    fn link_info(meta: &fs::Metadata) -> (u64, u64) {
        use std::os::unix::fs::MetadataExt;
        (meta.nlink(), meta.ino())
    }

    #[cfg(not(unix))]
    fn link_info(_meta: &fs::Metadata) -> (u64, u64) {
        (1, 0)
    }

    struct Child {
        path: PathBuf,
        name: Vec<u8>,
        mtime_ns: i64,
        old: u32,
    }

    struct Frame {
        children: Vec<Child>,
        node: u32,
        old: u32,
        old_next: u32,
        reused: bool,
        dir_path: PathBuf,
    }

    impl Frame {
        fn more(&self, prev: Option<&Tree>) -> bool {
            if self.reused {
                prev.is_some_and(|t| self.old_next < t.end(self.old))
            } else {
                !self.children.is_empty()
            }
        }
    }

    pub struct Walk<'a> {
        cancel: &'a AtomicBool,
        pub size: Size,
        linked: HashSet<u64>,
        frames: Vec<Frame>,
        prev: Option<&'a Tree>,
        limit: u32,
        nodes: Vec<Node>,
        tree_names: Vec<u8>,
        pub listed: u32,
        overflow: bool,
        here: Size,
        here_shared: bool,
    }

    impl<'a> Walk<'a> {
        pub fn new(cancel: &'a AtomicBool, prev: Option<&'a Tree>, limit: u32) -> Self {
            Self {
                cancel,
                size: Size::default(),
                linked: HashSet::new(),
                frames: Vec::new(),
                prev,
                limit,
                nodes: Vec::new(),
                tree_names: Vec::new(),
                listed: 0,
                overflow: false,
                here: Size::default(),
                here_shared: false,
            }
        }

        pub fn reset(&mut self, prev: Option<&'a Tree>) {
            self.size = Size::default();
            self.linked.clear();
            self.frames.clear();
            self.nodes.clear();
            self.tree_names.clear();
            self.prev = prev;
            self.listed = 0;
            self.overflow = false;
        }

        pub fn walk_path(&mut self, path: &Path) {
            let Ok(meta) = fs::symlink_metadata(path) else {
                return;
            };
            let (sec, ns) = mtime_of(&meta);
            self.size.newest = self.size.newest.max(sec);
            if meta.file_type().is_dir() {
                let old = self
                    .prev
                    .and_then(|t| if t.nodes.is_empty() { None } else { Some(0u32) })
                    .unwrap_or(NONE);
                self.enter(
                    Child {
                        path: path.to_path_buf(),
                        name: Vec::new(),
                        mtime_ns: ns,
                        old,
                    },
                    true,
                );
                while let Some(c) = self.descend() {
                    self.enter(c, false);
                }
                self.frames.clear();
            } else {
                self.size.bytes += alloc_bytes(&meta);
                self.size.files += 1;
            }
        }

        pub fn take_tree(&mut self) -> Option<Tree> {
            if self.limit == 0
                || self.overflow
                || self.nodes.is_empty()
                || self.cancel.load(Ordering::Relaxed)
            {
                return None;
            }
            Some(Tree {
                nodes: self.nodes.clone(),
                names: self.tree_names.clone(),
            })
        }

        fn record(&mut self, name: &[u8], mtime: i64) -> u32 {
            if self.limit == 0 || self.overflow {
                return NONE;
            }
            if self.nodes.len() >= self.limit as usize {
                self.overflow = true;
                return NONE;
            }
            let i = self.nodes.len() as u32;
            let name_at = self.tree_names.len() as u32;
            let name_len = name.len() as u32;
            self.nodes.push(Node {
                mtime,
                bytes: 0,
                files: 0,
                newest: 0,
                span: 1,
                name_at,
                name_len,
                shared: false,
            });
            self.tree_names.extend_from_slice(name);
            i
        }

        fn enter(&mut self, c: Child, is_root: bool) {
            let reused = c.old != NONE
                && self.prev.is_some_and(|t| {
                    let n = &t.nodes[c.old as usize];
                    !n.shared && n.mtime == c.mtime_ns
                });
            if !is_root {
                self.size.newest = self.size.newest.max(c.mtime_ns.div_euclid(NS_PER_S));
            }
            let node = self.record(&c.name, c.mtime_ns);
            self.here_shared = false;
            let mut children = Vec::new();
            if reused {
                let o = self.prev.expect("reused implies prev").nodes[c.old as usize];
                self.here = Size {
                    bytes: o.bytes,
                    files: o.files,
                    newest: o.newest,
                };
                self.size.bytes += o.bytes;
                self.size.files += o.files;
                self.size.newest = self.size.newest.max(o.newest);
            } else {
                self.here = Size::default();
                let Ok(rd) = fs::read_dir(&c.path) else {
                    self.listed = self.listed.saturating_add(1);
                    return;
                };
                for entry in rd.flatten() {
                    if self.cancel.load(Ordering::Relaxed) {
                        break;
                    }
                    let entry_path = entry.path();
                    let Ok(meta) = fs::symlink_metadata(&entry_path) else {
                        continue;
                    };
                    let (sec, ns) = mtime_of(&meta);
                    self.size.newest = self.size.newest.max(sec);
                    self.here.newest = self.here.newest.max(sec);
                    if meta.file_type().is_dir() {
                        let name = entry.file_name().as_bytes().to_vec();
                        let old = Self::match_child(self.prev, c.old, &name);
                        children.push(Child {
                            path: entry_path,
                            name,
                            mtime_ns: ns,
                            old,
                        });
                        continue;
                    }
                    let (nlink, ino) = link_info(&meta);
                    if nlink > 1 {
                        self.here_shared = true;
                        if !self.linked.insert(ino) {
                            continue;
                        }
                    }
                    let bytes = alloc_bytes(&meta);
                    self.size.bytes += bytes;
                    self.size.files += 1;
                    self.here.bytes += bytes;
                    self.here.files += 1;
                }
                self.listed = self.listed.saturating_add(1);
            }
            if node != NONE {
                let n = &mut self.nodes[node as usize];
                n.bytes = self.here.bytes;
                n.files = self.here.files;
                n.newest = self.here.newest;
                n.shared = self.here_shared;
            }
            self.frames.push(Frame {
                children,
                node,
                old: c.old,
                old_next: c.old.wrapping_add(1),
                reused,
                dir_path: c.path,
            });
        }

        fn descend(&mut self) -> Option<Child> {
            while !self.frames.is_empty() && !self.cancel.load(Ordering::Relaxed) {
                if !self.frames.last().unwrap().more(self.prev) {
                    let top = self.frames.pop().unwrap();
                    if top.node != NONE {
                        self.nodes[top.node as usize].span = (self.nodes.len() as u32) - top.node;
                    }
                    continue;
                }
                let top = self.frames.last_mut().unwrap();
                if top.reused {
                    let t = self.prev.expect("reused implies prev");
                    let i = top.old_next;
                    top.old_next = t.end(i);
                    let name = t.name(i).to_vec();
                    let child_path = top.dir_path.join(std::ffi::OsStr::from_bytes(&name));
                    let Ok(meta) = fs::symlink_metadata(&child_path) else {
                        continue;
                    };
                    if !meta.file_type().is_dir() {
                        continue;
                    }
                    let (_, ns) = mtime_of(&meta);
                    return Some(Child {
                        path: child_path,
                        name,
                        mtime_ns: ns,
                        old: i,
                    });
                }
                if let Some(c) = top.children.pop() {
                    return Some(c);
                }
            }
            None
        }

        fn match_child(prev: Option<&Tree>, parent_old: u32, name: &[u8]) -> u32 {
            if parent_old == NONE {
                return NONE;
            }
            let Some(t) = prev else {
                return NONE;
            };
            let first = parent_old + 1;
            let last = t.end(parent_old);
            let mut c = first;
            while c < last {
                if t.name(c) == name {
                    return c;
                }
                c = t.end(c);
            }
            NONE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn temp_dir(label: &str) -> PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!(
            "nanokeep-walk-{label}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn measure_counts_files_and_dedups_hardlinks() {
        let root = temp_dir("basic");
        let sub = root.join("sub");
        fs::create_dir_all(&sub).unwrap();
        let a = sub.join("a.bin");
        let b = sub.join("b.bin");
        fs::write(&a, vec![1u8; 8192]).unwrap();
        fs::hard_link(&a, &b).unwrap();
        let c = root.join("c.bin");
        fs::write(&c, vec![2u8; 4096]).unwrap();

        let sz = measure(&root);
        assert_eq!(sz.files, 2);
        assert!(sz.bytes >= 12288);
        assert!(sz.newest > 0);
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn measure_again_reuses_tree_and_respects_cache_limit() {
        let root = temp_dir("reuse");
        let sub = root.join("sub");
        fs::create_dir_all(&sub).unwrap();
        fs::write(sub.join("one"), vec![0u8; 4096]).unwrap();
        let first = measure_again(&root, None, MAX_NODES as u32);
        assert!(first.tree.is_some());
        assert_eq!(first.listed, 2);
        assert_eq!(first.size.files, 1);

        let second = measure_again(&root, first.tree.as_ref(), MAX_NODES as u32);
        assert_eq!(second.size.files, 1);
        assert_eq!(second.size.bytes, first.size.bytes);
        assert_eq!(second.listed, 0);

        let capped = measure_again(&root, None, 1);
        assert!(capped.tree.is_none());

        let mut cache = Cache::default();
        let half = MAX_NODES / 2 + 1;
        let big = Tree {
            nodes: vec![
                Node {
                    mtime: 0,
                    bytes: 0,
                    files: 0,
                    newest: 0,
                    span: 1,
                    name_at: 0,
                    name_len: 0,
                    shared: false,
                };
                half
            ],
            names: Vec::new(),
        };
        cache.put(Path::new("/a"), big.clone());
        assert_eq!(cache.nodes(), half);
        assert!(cache.get(Path::new("/a")).is_some());
        cache.put(Path::new("/b"), big);
        assert_eq!(cache.nodes(), half);
        assert!(cache.get(Path::new("/b")).is_none());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn pool_measures_multiple_paths_and_updates_atomics() {
        let root = temp_dir("pool");
        let p1 = root.join("one");
        let p2 = root.join("two");
        fs::create_dir_all(&p1).unwrap();
        fs::create_dir_all(&p2).unwrap();
        fs::write(p1.join("f"), vec![3u8; 4096]).unwrap();
        fs::write(p2.join("f"), vec![4u8; 8192]).unwrap();

        let paths = [p1, p2];
        let mut out = [Size::default(); 2];
        let mut trees = [None, None];
        let cancel = AtomicBool::new(false);
        let measured = AtomicU64::new(0);
        let listed = AtomicU64::new(0);
        let mut pool = Pool {
            paths: &paths,
            out: &mut out,
            cancel: &cancel,
            measured: Some(&measured),
            listed: Some(&listed),
            prev: &[],
            trees: Some(&mut trees),
            limit: MAX_NODES as u32,
        };
        pool.run();
        assert_eq!(out[0].files, 1);
        assert_eq!(out[1].files, 1);
        assert_eq!(
            measured.load(Ordering::Relaxed),
            out[0].bytes + out[1].bytes
        );
        assert_eq!(listed.load(Ordering::Relaxed), 2);
        assert!(trees[0].is_some());
        assert!(trees[1].is_some());
        let _ = fs::remove_dir_all(&root);
    }
}
