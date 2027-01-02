use std::fs::File;
use std::io::Read;
use std::path::Path;

const MAX_SIZE: usize = 1 << 20;

/// Reads at most 1 MiB from `path`.
pub fn read_file(path: &Path) -> std::io::Result<Vec<u8>> {
    let file = File::open(path)?;
    let mut out = Vec::new();
    file.take(MAX_SIZE as u64).read_to_end(&mut out)?;
    Ok(out)
}

/// Extracts the string value for top-level dictionary `key` from an XML or `bplist00` plist.
/// Returns `None` on missing keys, non-string values, or malformed input.
pub fn string(data: &[u8], key: &str) -> Option<String> {
    if data.starts_with(b"bplist00") {
        return binary_string(data, key);
    }
    xml_string(data, key)
}

struct Tag<'a> {
    name: &'a [u8],
    close: bool,
    empty: bool,
    end: usize,
}

fn find_byte(data: &[u8], from: usize, needle: u8) -> Option<usize> {
    data.get(from..)?
        .iter()
        .position(|&b| b == needle)
        .map(|i| from + i)
}

fn find_subslice(data: &[u8], from: usize, needle: &[u8]) -> Option<usize> {
    let hay = data.get(from..)?;
    if needle.is_empty() {
        return Some(from);
    }
    hay.windows(needle.len())
        .position(|w| w == needle)
        .map(|i| from + i)
}

fn next_tag(data: &[u8], from: usize) -> Option<Tag<'_>> {
    let mut pos = from;
    while let Some(lt) = find_byte(data, pos, b'<') {
        if data.get(lt..).is_some_and(|s| s.starts_with(b"<!--")) {
            let end = find_subslice(data, lt.checked_add(4)?, b"-->")?;
            pos = end.checked_add(3)?;
            continue;
        }
        let gt = find_byte(data, lt, b'>')?;
        let next = data[lt + 1];
        if next == b'?' || next == b'!' {
            pos = gt + 1;
            continue;
        }
        let close = next == b'/';
        let start = lt + 1 + usize::from(close);
        let empty = gt > start && data[gt - 1] == b'/';
        let end_body = gt - usize::from(empty);
        let body = &data[start..end_body];
        let name_end = body
            .iter()
            .position(|&b| matches!(b, b' ' | b'\t' | b'\r' | b'\n'))
            .unwrap_or(body.len());
        return Some(Tag {
            name: &body[..name_end],
            close,
            empty,
            end: gt + 1,
        });
    }
    None
}

fn xml_string(data: &[u8], key: &str) -> Option<String> {
    let mut tag = next_tag(data, 0)?;
    while tag.name != b"dict" || tag.close {
        tag = next_tag(data, tag.end)?;
    }
    if tag.empty {
        return None;
    }
    let mut depth: usize = 0;
    let mut matched = false;
    while let Some(t) = next_tag(data, tag.end) {
        tag = t;
        let nests = tag.name == b"dict" || tag.name == b"array";
        if tag.close {
            if !nests {
                continue;
            }
            if depth == 0 {
                return None;
            }
            depth -= 1;
            continue;
        }
        if depth == 0 {
            if tag.name == b"key" && !tag.empty {
                let end = find_subslice(data, tag.end, b"</key>")?;
                matched = &data[tag.end..end] == key.as_bytes();
                tag.end = end;
                continue;
            }
            if matched {
                if tag.name != b"string" {
                    return None;
                }
                if tag.empty {
                    return Some(String::new());
                }
                let end = find_subslice(data, tag.end, b"</string>")?;
                return unescape(&data[tag.end..end]);
            }
        }
        if nests && !tag.empty {
            depth = depth.checked_add(1)?;
        }
    }
    None
}

fn unescape(text: &[u8]) -> Option<String> {
    let mut out = Vec::with_capacity(text.len());
    let mut i = 0;
    while i < text.len() {
        if text[i] == b'&'
            && let Some(semi) = find_byte(text, i, b';')
        {
            let entity = &text[i + 1..semi];
            let named = match entity {
                b"amp" => Some(b'&'),
                b"lt" => Some(b'<'),
                b"gt" => Some(b'>'),
                b"quot" => Some(b'"'),
                b"apos" => Some(b'\''),
                _ => None,
            };
            if let Some(byte) = named {
                out.push(byte);
                i = semi + 1;
                continue;
            }
            if entity.len() > 1 && entity[0] == b'#' {
                let parsed = if entity[1] == b'x' {
                    std::str::from_utf8(&entity[2..])
                        .ok()
                        .and_then(|s| u32::from_str_radix(s, 16).ok())
                } else {
                    std::str::from_utf8(&entity[1..])
                        .ok()
                        .and_then(|s| s.parse::<u32>().ok())
                };
                if let Some(code) = parsed.filter(|&c| c <= 0x1f_ffff) {
                    if let Some(ch) = char::from_u32(code) {
                        let mut utf8 = [0u8; 4];
                        out.extend_from_slice(ch.encode_utf8(&mut utf8).as_bytes());
                    }
                    i = semi + 1;
                    continue;
                }
            }
        }
        out.push(text[i]);
        i += 1;
    }
    String::from_utf8(out).ok()
}

struct Binary<'a> {
    data: &'a [u8],
    offset_size: u8,
    ref_size: u8,
    count: u64,
    table: u64,
}

struct Head {
    kind: u8,
    len: u64,
    body: u64,
}

impl<'a> Binary<'a> {
    fn read_int(data: &[u8], at: u64, size: u8) -> Option<u64> {
        if size == 0 || size > 8 {
            return None;
        }
        let start = usize::try_from(at).ok()?;
        let end = start.checked_add(usize::from(size))?;
        let slice = data.get(start..end)?;
        let mut v = 0u64;
        for &b in slice {
            v = (v << 8) | u64::from(b);
        }
        Some(v)
    }

    fn offset(base: u64, index: u64, size: u64) -> Option<u64> {
        base.checked_add(index.checked_mul(size)?)
    }

    fn object(&self, index: u64) -> Option<u64> {
        if index >= self.count {
            return None;
        }
        let at = Self::offset(self.table, index, u64::from(self.offset_size))?;
        Self::read_int(self.data, at, self.offset_size)
    }

    fn obj_ref(&self, at: u64, i: u64) -> Option<u64> {
        let pos = Self::offset(at, i, u64::from(self.ref_size))?;
        Self::read_int(self.data, pos, self.ref_size)
    }

    fn fits(&self, at: u64, len: u64) -> bool {
        let total = self.data.len() as u64;
        at <= total && len <= total - at
    }

    fn head(&self, at: u64) -> Option<Head> {
        let pos = usize::try_from(at).ok()?;
        let marker = *self.data.get(pos)?;
        let info = marker & 0x0f;
        if info != 0x0f {
            return Some(Head {
                kind: marker >> 4,
                len: u64::from(info),
                body: at.checked_add(1)?,
            });
        }
        let len_byte = *self.data.get(pos.checked_add(1)?)?;
        if len_byte >> 4 != 1 {
            return None;
        }
        let power = len_byte & 0x0f;
        if power > 3 {
            return None;
        }
        let size = 1u8 << power;
        let len_at = at.checked_add(2)?;
        let len = Self::read_int(self.data, len_at, size)?;
        Some(Head {
            kind: marker >> 4,
            len,
            body: len_at.checked_add(u64::from(size))?,
        })
    }

    fn ascii(&self, h: &Head) -> Option<&'a [u8]> {
        if h.kind != 5 || !self.fits(h.body, h.len) {
            return None;
        }
        let start = usize::try_from(h.body).ok()?;
        let len = usize::try_from(h.len).ok()?;
        self.data.get(start..start.checked_add(len)?)
    }
}

fn binary_string(data: &[u8], key: &str) -> Option<String> {
    if data.len() < 40 {
        return None;
    }
    let trailer = &data[data.len() - 32..];
    let b = Binary {
        data,
        offset_size: trailer[6],
        ref_size: trailer[7],
        count: Binary::read_int(trailer, 8, 8)?,
        table: Binary::read_int(trailer, 24, 8)?,
    };
    let root = b.head(b.object(Binary::read_int(trailer, 16, 8)?)?)?;
    if root.kind != 0x0d || root.len > data.len() as u64 {
        return None;
    }
    for i in 0..root.len {
        let k = b.head(b.object(b.obj_ref(root.body, i)?)?)?;
        if k.kind != 5 || b.ascii(&k)? != key.as_bytes() {
            continue;
        }
        let val_idx = b.obj_ref(root.body, root.len.checked_add(i)?)?;
        let v = b.head(b.object(val_idx)?)?;
        if v.kind == 5 {
            return String::from_utf8(b.ascii(&v)?.to_vec()).ok();
        }
        if v.kind != 6 || v.len > data.len() as u64 {
            return None;
        }
        let byte_len = v.len.checked_mul(2)?;
        if !b.fits(v.body, byte_len) {
            return None;
        }
        let start = usize::try_from(v.body).ok()?;
        let count = usize::try_from(v.len).ok()?;
        let mut units = Vec::with_capacity(count);
        for j in 0..count {
            let off = start + j * 2;
            units.push(u16::from_be_bytes([data[off], data[off + 1]]));
        }
        return String::from_utf16(&units).ok();
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn build_bplist(entries: &[(&str, BVal<'_>)]) -> Vec<u8> {
        let mut buf = b"bplist00".to_vec();
        let mut offsets = Vec::new();
        let push_len = |out: &mut Vec<u8>, kind: u8, len: usize| {
            if len < 15 {
                out.push((kind << 4) | (len as u8));
            } else {
                out.push((kind << 4) | 0x0f);
                if len <= u8::MAX as usize {
                    out.push(0x10);
                    out.push(len as u8);
                } else {
                    out.push(0x11);
                    out.extend_from_slice(&(len as u16).to_be_bytes());
                }
            }
        };

        // Reserve object 0 for the root dictionary, keys at 1..=n, vals at n+1..=2n.
        let n = entries.len();
        let dict_off = buf.len();
        offsets.push(dict_off);
        push_len(&mut buf, 0x0d, n);
        for i in 0..n {
            buf.push((1 + i) as u8);
        }
        for i in 0..n {
            buf.push((1 + n + i) as u8);
        }
        for &(k, _) in entries {
            offsets.push(buf.len());
            push_len(&mut buf, 0x05, k.len());
            buf.extend_from_slice(k.as_bytes());
        }
        for &(_, ref v) in entries {
            offsets.push(buf.len());
            match v {
                BVal::Ascii(s) => {
                    push_len(&mut buf, 0x05, s.len());
                    buf.extend_from_slice(s.as_bytes());
                }
                BVal::Utf16(s) => {
                    let units: Vec<u16> = s.encode_utf16().collect();
                    push_len(&mut buf, 0x06, units.len());
                    for u in units {
                        buf.extend_from_slice(&u.to_be_bytes());
                    }
                }
                BVal::Int(x) => {
                    buf.push(0x10);
                    buf.push(*x);
                }
            }
        }
        let table = buf.len() as u64;
        for off in &offsets {
            buf.extend_from_slice(&(*off as u16).to_be_bytes());
        }
        buf.extend_from_slice(&[0u8; 6]);
        buf.push(2); // offset_size
        buf.push(1); // ref_size
        buf.extend_from_slice(&(offsets.len() as u64).to_be_bytes());
        buf.extend_from_slice(&0u64.to_be_bytes()); // root object index
        buf.extend_from_slice(&table.to_be_bytes());
        buf
    }

    enum BVal<'a> {
        Ascii(&'a str),
        Utf16(&'a str),
        Int(u8),
    }

    #[test]
    fn xml_reads_strings_entities_empty_and_skips_nested() {
        let xml = br#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- <key>CFBundleName</key><string>Fake</string> -->
<plist version="1.0">
<dict>
  <key>Nested</key>
  <dict>
    <key>CFBundleName</key>
    <string>Wrong</string>
  </dict>
  <key>List</key>
  <array>
    <dict><key>CFBundleName</key><string>AlsoWrong</string></dict>
    <string>Item</string>
  </array>
  <key>CFBundleName</key>
  <string>A &amp; B &lt;C&gt; &quot;D&quot; &apos;E&apos; &#65; &#x2603;</string>
  <key>Empty</key>
  <string/>
  <key>Number</key>
  <integer>42</integer>
  <key>CFBundleShortVersionString</key>
  <string>1.2.3</string>
  <key>LongLiteral</key>
  <string>&#xFFFFFFFF;&amp;ok&#;</string>
</dict>
</plist>"#;

        assert_eq!(
            string(xml, "CFBundleName").as_deref(),
            Some("A & B <C> \"D\" 'E' A \u{2603}")
        );
        assert_eq!(string(xml, "Empty").as_deref(), Some(""));
        assert_eq!(string(xml, "Number"), None);
        assert_eq!(
            string(xml, "CFBundleShortVersionString").as_deref(),
            Some("1.2.3")
        );
        assert_eq!(
            string(xml, "LongLiteral").as_deref(),
            Some("&#xFFFFFFFF;&ok&#;")
        );
        assert_eq!(string(xml, "Missing"), None);
    }

    #[test]
    fn binary_reads_ascii_and_utf16be_and_extended_length() {
        let long = "VeryLongBundleName0123456789";
        let data = build_bplist(&[
            ("CFBundleName", BVal::Ascii(long)),
            ("CFBundleDisplayName", BVal::Utf16("Caf\u{00e9} \u{2615}")),
            ("Count", BVal::Int(7)),
        ]);
        assert_eq!(string(&data, "CFBundleName").as_deref(), Some(long));
        assert_eq!(
            string(&data, "CFBundleDisplayName").as_deref(),
            Some("Caf\u{00e9} \u{2615}")
        );
        assert_eq!(string(&data, "Count"), None);
        assert_eq!(string(&data, "Missing"), None);
    }

    #[test]
    fn hostile_and_truncated_inputs_return_none() {
        let good = build_bplist(&[
            ("CFBundleName", BVal::Ascii("nanokeep")),
            ("CFBundleDisplayName", BVal::Utf16("Nano\u{2615}")),
        ]);
        for cut in 0..good.len() {
            assert_eq!(string(&good[..cut], "CFBundleName"), None);
        }
        let mut bad = good.clone();
        for i in 0..good.len() {
            for &v in &[0x00u8, 0x18, 0x1f, 0x6f, 0xdf, 0xff] {
                bad.copy_from_slice(&good);
                bad[i] = v;
                let _ = string(&bad, "CFBundleName");
                if i + 1 < bad.len() {
                    bad[i] = v | 0x0f;
                    bad[i + 1] = 0x1c;
                    let _ = string(&bad, "CFBundleName");
                }
            }
        }
        for xml in [
            "</>",
            "<dict></>",
            "<dict/>",
            "<!-- unterminated",
            "<!--->",
            "<plist><dict><key>CFBundleName</key></",
            "<dict><key>CFBundleName</key><string>&#xFFFFFFFF;&#;&",
            "<",
            "<dict",
            "",
        ] {
            assert_eq!(string(xml.as_bytes(), "CFBundleName"), None);
        }
    }

    #[test]
    fn read_file_caps_at_one_mib() {
        let dir = std::env::temp_dir().join(format!(
            "nanokeep-plist-test-{}-{}",
            std::process::id(),
            MAX_SIZE
        ));
        let _ = std::fs::create_dir_all(&dir);
        let file = dir.join("big.plist");
        std::fs::write(&file, vec![b'a'; MAX_SIZE + 4096]).unwrap();
        let got = read_file(&file).unwrap();
        assert_eq!(got.len(), MAX_SIZE);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
