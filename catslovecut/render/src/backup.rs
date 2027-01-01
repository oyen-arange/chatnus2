//! Motive's backup of every project (not in AM): the projects folder as one stored (uncompressed)
//! zip, written file by file so large videos never sit in memory, and read back by
//! [`crate::package`]'s zip reader.

use crate::package;
use std::fs::File;
use std::io::{self, BufWriter, Read, Write};
use std::path::{Component, Path, PathBuf};

/// Every file under `dir`, as paths relative to it with `/` between folders, sorted.
fn files(dir: &Path) -> io::Result<Vec<String>> {
    let mut out = Vec::new();
    let mut todo = vec![dir.to_path_buf()];
    while let Some(d) = todo.pop() {
        for e in std::fs::read_dir(&d)? {
            let p = e?.path();
            if p.is_dir() {
                todo.push(p);
            } else if let Ok(rel) = p.strip_prefix(dir) {
                out.push(rel.components().map(|c| c.as_os_str().to_string_lossy()).collect::<Vec<_>>().join("/"));
            }
        }
    }
    out.sort();
    Ok(out)
}

fn crc_of(path: &Path) -> io::Result<(u32, u64)> {
    let (mut crc, mut f, mut buf) = (flate2::Crc::new(), File::open(path)?, vec![0; 1 << 16]);
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            return Ok((crc.sum(), crc.amount().into()));
        }
        crc.update(&buf[..n]);
    }
}

/// The backup entry listing files whose content is another entry's: `copy<TAB>original` lines.
/// Project media are links to one pooled file, so a picture used by many projects is kept once.
const LINKS: &str = "motive-links.txt";

/// Writes every file under `dir` into the zip `out`, stored, each content once; returns the file
/// count.
// shortcut: no zip64, so a backup stops at 4 GB or 65535 files; add zip64 when one gets that big.
pub fn write(dir: &Path, out: &Path) -> Result<usize, String> {
    let all = files(dir).map_err(|e| e.to_string())?;
    let (mut names, mut links, mut first) = (Vec::<String>::new(), String::new(), std::collections::HashMap::new());
    for name in &all {
        let real = std::fs::canonicalize(dir.join(name)).map_err(|e| format!("{name}: {e}"))?;
        match first.get(&real) {
            Some(orig) => links.push_str(&format!("{name}\t{orig}\n")),
            None => {
                first.insert(real, name.clone());
                names.push(name.clone());
            }
        }
    }
    let mut entries: Vec<(String, PathBuf)> = names.into_iter().map(|n| (n.clone(), dir.join(n))).collect();
    let links_file = (!links.is_empty()).then(|| out.with_extension("links"));
    if let Some(l) = &links_file {
        std::fs::write(l, &links).map_err(|e| e.to_string())?;
        entries.push((LINKS.into(), l.clone()));
    }
    let written = write_entries(&entries, out);
    if let Some(l) = &links_file {
        let _ = std::fs::remove_file(l);
    }
    written.map(|_| all.len())
}

/// Writes each (entry name, file) into the zip `out`, stored.
pub(crate) fn write_entries(entries: &[(String, PathBuf)], out: &Path) -> Result<(), String> {
    if entries.len() > u16::MAX as usize {
        return Err("too many files for one backup".into());
    }
    let too_big = || "the backup is over 4 GB, which Motive cannot write yet".to_string();
    let mut w = BufWriter::new(File::create(out).map_err(|e| format!("{}: {e}", out.display()))?);
    let (mut at, mut dir_rec) = (0u64, Vec::new());
    for (name, path) in entries {
        let (crc, len) = crc_of(path).map_err(|e| format!("{name}: {e}"))?;
        let len32 = u32::try_from(len).map_err(|_| too_big())?;
        let at32 = u32::try_from(at).map_err(|_| too_big())?;
        let mut h = Vec::with_capacity(30 + name.len());
        h.extend(0x0403_4b50u32.to_le_bytes());
        h.extend([20, 0, 0, 8, 0, 0, 0, 0, 0x21, 0]); // version, UTF-8 names, stored, 1980-01-01
        h.extend(crc.to_le_bytes());
        h.extend(len32.to_le_bytes());
        h.extend(len32.to_le_bytes());
        h.extend((name.len() as u16).to_le_bytes());
        h.extend([0, 0]);
        h.extend(name.as_bytes());
        w.write_all(&h).map_err(|e| e.to_string())?;
        let copied = io::copy(&mut File::open(path).map_err(|e| format!("{name}: {e}"))?.take(len), &mut w).map_err(|e| format!("{name}: {e}"))?;
        if copied != len {
            return Err(format!("{name} changed while it was saved"));
        }
        dir_rec.extend(0x0201_4b50u32.to_le_bytes());
        dir_rec.extend([20, 0, 20, 0, 0, 8, 0, 0, 0, 0, 0x21, 0]);
        dir_rec.extend(crc.to_le_bytes());
        dir_rec.extend(len32.to_le_bytes());
        dir_rec.extend(len32.to_le_bytes());
        dir_rec.extend((name.len() as u16).to_le_bytes());
        dir_rec.extend([0; 12]);
        dir_rec.extend(at32.to_le_bytes());
        dir_rec.extend(name.as_bytes());
        at += h.len() as u64 + len;
    }
    let start = u32::try_from(at).map_err(|_| too_big())?;
    let n = entries.len() as u16;
    let mut tail = Vec::new();
    tail.extend(0x0605_4b50u32.to_le_bytes());
    tail.extend([0; 4]);
    tail.extend(n.to_le_bytes());
    tail.extend(n.to_le_bytes());
    tail.extend((dir_rec.len() as u32).to_le_bytes());
    tail.extend(start.to_le_bytes());
    tail.extend([0, 0]);
    w.write_all(&dir_rec).and_then(|_| w.write_all(&tail)).and_then(|_| w.flush()).map_err(|e| e.to_string())
}

/// `name` under `dest`, if it is a relative path that stays inside it.
fn inside(dest: &Path, name: &str) -> Option<PathBuf> {
    let rel = Path::new(name);
    let ok = !name.is_empty() && !name.contains(['\\', '\0']) && rel.components().all(|c| matches!(c, Component::Normal(_)));
    ok.then(|| dest.join(rel))
}

/// Unpacks the backup `zip` into `dest`, skipping any entry that would land outside it; returns
/// the file count.
pub fn read(zip: &Path, dest: &Path) -> Result<usize, String> {
    let mut f = File::open(zip).map_err(|e| format!("{}: {e}", zip.display()))?;
    let entries = package::entries(&mut f)?;
    let (mut n, mut links) = (0, String::new());
    for e in &entries {
        if e.name == LINKS {
            package::open(&mut f, e)?.read_to_string(&mut links).map_err(|err| format!("{LINKS}: {err}"))?;
            continue;
        }
        if e.name.ends_with('/') {
            continue;
        }
        let Some(to) = inside(dest, &e.name) else { continue };
        if let Some(parent) = to.parent() {
            std::fs::create_dir_all(parent).map_err(|err| err.to_string())?;
        }
        let mut out = File::create(&to).map_err(|err| format!("{}: {err}", e.name))?;
        io::copy(&mut package::open(&mut f, e)?, &mut out).map_err(|err| format!("{}: {err}", e.name))?;
        n += 1;
    }
    // Real copies, not links: the restored projects outlive this unpacked folder.
    for line in links.lines() {
        let Some((copy, orig)) = line.split_once('\t') else { continue };
        let (Some(to), Some(from)) = (inside(dest, copy), inside(dest, orig)) else { continue };
        if let Some(parent) = to.parent() {
            std::fs::create_dir_all(parent).map_err(|err| err.to_string())?;
        }
        std::fs::copy(&from, &to).map_err(|err| format!("{copy}: {err}"))?;
        n += 1;
    }
    Ok(n)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_backup_reads_back_the_same_files() {
        let root = std::env::temp_dir().join(format!("am-backup-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let src = root.join("projects");
        std::fs::create_dir_all(src.join("1/media")).unwrap();
        std::fs::write(src.join("1/project.xml"), b"<scene/>").unwrap();
        let clip: Vec<u8> = (0..200_000u32).map(|i| (i * 7) as u8).collect();
        std::fs::write(src.join("1/media/clip.mp4"), &clip).unwrap();
        std::fs::create_dir_all(src.join("2")).unwrap();
        std::fs::write(src.join("2/project.xml"), b"").unwrap();
        let zip = root.join("b.zip");
        assert_eq!(write(&src, &zip).unwrap(), 3);
        let back = root.join("back");
        assert_eq!(read(&zip, &back).unwrap(), 3);
        assert_eq!(std::fs::read(back.join("1/media/clip.mp4")).unwrap(), clip);
        assert_eq!(std::fs::read(back.join("1/project.xml")).unwrap(), b"<scene/>");
        assert!(back.join("2/project.xml").exists());
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn linked_media_is_kept_once() {
        let root = std::env::temp_dir().join(format!("am-backup-links-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let (src, pool) = (root.join("projects"), root.join("pool"));
        std::fs::create_dir_all(&pool).unwrap();
        let clip: Vec<u8> = (0..300_000u32).map(|i| (i * 13) as u8).collect();
        std::fs::write(pool.join("a.mp4"), &clip).unwrap();
        for p in ["1", "2", "3"] {
            std::fs::create_dir_all(src.join(p).join("media")).unwrap();
            std::fs::write(src.join(p).join("project.xml"), b"<scene/>").unwrap();
            std::os::unix::fs::symlink(pool.join("a.mp4"), src.join(p).join("media/clip.mp4")).unwrap();
        }
        let zip = root.join("b.zip");
        assert_eq!(write(&src, &zip).unwrap(), 6);
        let size = std::fs::metadata(&zip).unwrap().len();
        assert!(size < clip.len() as u64 + 10_000, "{size}");
        let back = root.join("back");
        assert_eq!(read(&zip, &back).unwrap(), 6);
        for p in ["1", "2", "3"] {
            let f = back.join(p).join("media/clip.mp4");
            assert!(!std::fs::symlink_metadata(&f).unwrap().file_type().is_symlink());
            assert_eq!(std::fs::read(f).unwrap(), clip);
        }
        assert!(!back.join(LINKS).exists());
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn entries_cannot_leave_the_folder() {
        let d = Path::new("/x");
        assert_eq!(inside(d, "1/media/a.png"), Some(PathBuf::from("/x/1/media/a.png")));
        for bad in ["../a", "/etc/passwd", "1/../../a", "a\\..\\b", ""] {
            assert_eq!(inside(d, bad), None, "{bad}");
        }
    }
}
