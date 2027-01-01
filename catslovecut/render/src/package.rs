//! AM project packages (`.amproj`): a zip with the project XML, the media files under their own
//! names, and `manifest.txt` (`uZ/Mo.java` writes it). The XML names its media `amproj:<entry>`,
//! which the renderer finds in the folder the media are unpacked to.

use flate2::read::DeflateDecoder;
use std::collections::HashMap;
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::path::Path;

pub(crate) struct Entry {
    pub(crate) name: String,
    method: u16,
    size: u64,
    offset: u64,
}

fn u16_at(b: &[u8], i: usize) -> u16 {
    u16::from_le_bytes([b[i], b[i + 1]])
}

fn u32_at(b: &[u8], i: usize) -> u32 {
    u32::from_le_bytes([b[i], b[i + 1], b[i + 2], b[i + 3]])
}

/// The central directory: Java's ZipOutputStream writes sizes only there, after each entry.
pub(crate) fn entries(f: &mut File) -> Result<Vec<Entry>, String> {
    let bad = |what: &str| format!("not a project package: {what}");
    let len = f.metadata().map_err(|e| e.to_string())?.len();
    // The end record is 22 bytes plus a comment of at most 65535.
    let tail_len = len.min(22 + 65535);
    let mut tail = vec![0; tail_len as usize];
    f.seek(SeekFrom::Start(len - tail_len)).and_then(|_| f.read_exact(&mut tail)).map_err(|e| e.to_string())?;
    let end = (0..tail.len().saturating_sub(21)).rev().find(|&i| u32_at(&tail, i) == 0x0605_4b50).ok_or_else(|| bad("no zip end record"))?;
    let (count, dir_len, dir_at) = (u16_at(&tail, end + 10), u32_at(&tail, end + 12), u32_at(&tail, end + 16));
    if dir_at == u32::MAX || u64::from(dir_at) + u64::from(dir_len) > len {
        return Err(bad("zip64 or a broken directory"));
    }
    let mut dir = vec![0; dir_len as usize];
    f.seek(SeekFrom::Start(dir_at.into())).and_then(|_| f.read_exact(&mut dir)).map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    let mut i = 0;
    for _ in 0..count {
        if i + 46 > dir.len() || u32_at(&dir, i) != 0x0201_4b50 {
            return Err(bad("broken directory"));
        }
        let name_len = u16_at(&dir, i + 28) as usize;
        let next = i + 46 + name_len + u16_at(&dir, i + 30) as usize + u16_at(&dir, i + 32) as usize;
        let name = dir.get(i + 46..i + 46 + name_len).ok_or_else(|| bad("broken directory"))?;
        out.push(Entry {
            name: String::from_utf8_lossy(name).into_owned(),
            method: u16_at(&dir, i + 10),
            size: u32_at(&dir, i + 24).into(),
            offset: u32_at(&dir, i + 42).into(),
        });
        i = next;
    }
    Ok(out)
}

/// The entry's bytes, at most its stated size.
pub(crate) fn open<'a>(f: &'a mut File, e: &Entry) -> Result<Box<dyn Read + 'a>, String> {
    let mut head = [0; 30];
    f.seek(SeekFrom::Start(e.offset)).and_then(|_| f.read_exact(&mut head)).map_err(|err| err.to_string())?;
    if u32_at(&head, 0) != 0x0403_4b50 {
        return Err(format!("{}: broken entry", e.name));
    }
    f.seek(SeekFrom::Current(i64::from(u16_at(&head, 26)) + i64::from(u16_at(&head, 28)))).map_err(|err| err.to_string())?;
    let r: Box<dyn Read> = match e.method {
        0 => Box::new(f),
        8 => Box::new(DeflateDecoder::new(f)),
        m => return Err(format!("{}: compression method {m} is not supported", e.name)),
    };
    Ok(Box::new(r.take(e.size)))
}

/// A media entry's name, if it is a plain file name that cannot leave the media folder.
fn safe_name(name: &str) -> Option<&str> {
    let ok = !name.is_empty() && name != "." && name != ".." && !name.contains(['/', '\\', '\0', ':']);
    ok.then_some(name)
}

/// Unpacks `package`: writes its media into `media` and returns each project XML with its entry
/// name, in the package's order. AM imports every project of a package (`uZ.M`), as a package
/// shared from several projects holds one XML each.
pub fn unpack(package: &Path, media: &Path) -> Result<Vec<(String, Vec<u8>)>, String> {
    let mut f = File::open(package).map_err(|e| format!("{}: {e}", package.display()))?;
    let entries = entries(&mut f)?;
    let mut projects = Vec::new();
    for xml in entries.iter().filter(|e| e.name.ends_with(".xml")) {
        if xml.size > am_core::MAX_BYTES as u64 {
            return Err(format!("{}: the project XML is {} bytes, limit is {}", xml.name, xml.size, am_core::MAX_BYTES));
        }
        let mut bytes = Vec::new();
        open(&mut f, xml)?.read_to_end(&mut bytes).map_err(|e| e.to_string())?;
        projects.push((xml.name.clone(), bytes));
    }
    if projects.is_empty() {
        return Err("the package holds no project XML".into());
    }
    // A scene naming its media elsewhere (Motive's gallery copies, see [`write`]) gets the
    // packaged file of the same `sig` instead.
    if let Some(m) = entries.iter().find(|e| e.name == "manifest.txt") {
        let mut text = String::new();
        open(&mut f, m)?.read_to_string(&mut text).map_err(|e| e.to_string())?;
        let packed: HashMap<&str, &str> = text.lines().filter_map(|l| l.split_once(':')).filter(|(_, n)| !n.contains(':')).collect();
        for (_, bytes) in &mut projects {
            *bytes = repoint(bytes, &packed);
        }
    }
    std::fs::create_dir_all(media).map_err(|e| e.to_string())?;
    for e in &entries {
        if e.name.ends_with(".xml") || e.name == "manifest.txt" {
            continue;
        }
        let Some(name) = safe_name(&e.name) else { continue };
        let mut out = File::create(media.join(name)).map_err(|err| err.to_string())?;
        io::copy(&mut open(&mut f, e)?, &mut out).map_err(|err| format!("{}: {err}", e.name))?;
    }
    Ok(projects)
}

/// `xml` with each media URI whose `<media>` entry has a `sig` in `packed` replaced by
/// `amproj:<entry>`; `xml` as it is when it does not parse.
fn repoint(xml: &[u8], packed: &HashMap<&str, &str>) -> Vec<u8> {
    let Ok(doc) = am_core::Document::parse(xml) else { return xml.to_vec() };
    let Ok((scene, _)) = am_core::model::read_project(&doc) else { return xml.to_vec() };
    let mut text = String::from_utf8_lossy(xml).into_owned();
    for m in &scene.media {
        let Some(name) = m.sig.as_deref().and_then(|s| packed.get(s)).and_then(|n| safe_name(n)) else { continue };
        if !m.uri.starts_with("amproj:") && !m.uri.is_empty() {
            text = text.replace(&format!("=\"{}\"", m.uri), &format!("=\"amproj:{name}\""));
        }
    }
    text.into_bytes()
}

/// Writes the project `xml` and the media it names from `media` as an AM project package at
/// `out`, the way `uZ/Mo.java` does; returns the media count. AM finds each file through
/// `manifest.txt` (`<hash>:<entry>`) and the `sig` of the scene's `<media>` entry for it, keeping
/// it as `am:<hash>.<ext>`, so the hash is the file's content (`uZ/M.java`). Pictures are kept as
/// they are: AM re-encodes PNG and WebP as WebP, which only makes the file smaller.
///
/// `device` maps entry names to a copy of the file in the phone's gallery (`content://media/...`).
/// AM's share import reads only the package's XML, so the scene names those copies, which AM opens
/// itself; the package still holds the file, and [`unpack`] points the scene back at it.
pub fn write(xml: &str, media: &Path, out: &Path, device: &HashMap<String, String>) -> Result<usize, String> {
    // Media URIs whose files Motive has, by entry name; AM reads `amproj:` from the package.
    let mut names = std::collections::BTreeSet::new();
    let mut remapped = String::with_capacity(xml.len());
    let mut rest = xml;
    while let Some(at) = rest.find("=\"") {
        let (head, tail) = rest.split_at(at + 2);
        remapped.push_str(head);
        let end = tail.find('"').unwrap_or(tail.len());
        let value = &tail[..end];
        let name = value.strip_prefix("amproj:").or_else(|| value.strip_prefix("am:"));
        match name.and_then(safe_name).filter(|n| media.join(n).is_file()) {
            Some(n) => {
                match device.get(n) {
                    Some(uri) => remapped.push_str(uri),
                    None => {
                        remapped.push_str("amproj:");
                        remapped.push_str(n);
                    }
                }
                names.insert(n.to_string());
            }
            None => remapped.push_str(value),
        }
        rest = &tail[end..];
    }
    remapped.push_str(rest);

    let doc = am_core::Document::parse(remapped.as_bytes()).map_err(|e| e.to_string())?;
    let (mut scene, _) = am_core::model::read_project(&doc).map_err(|e| e.to_string())?;
    let mut manifest = String::new();
    for n in &names {
        let file = media.join(n);
        let size = std::fs::metadata(&file).map_err(|e| format!("{n}: {e}"))?.len();
        let sig = format!("{:016x}{size:x}", crate::media_store::fnv(&file).map_err(|e| format!("{n}: {e}"))?);
        manifest.push_str(&format!("{sig}:{n}\n"));
        let uri = device.get(n).cloned().unwrap_or_else(|| format!("amproj:{n}"));
        match scene.media.iter_mut().find(|m| m.uri == uri) {
            Some(m) => m.sig = Some(sig),
            None => scene.media.push(am_core::model::Media {
                uri,
                filename: Some(n.clone()),
                title: Some(n.clone()),
                mime: None,
                duration_us: -1,
                size: size as i64,
                fphs: -1,
                sig: Some(sig),
                orientation: 0,
                info_updated: 0,
                width: -1,
                height: -1,
            }),
        }
    }
    // A media entry for a file left out would send AM looking for it in its own store.
    scene.media.retain(|m| !m.uri.starts_with("amproj:") || m.sig.is_some());

    let (xml_tmp, manifest_tmp) = (out.with_extension("xml.part"), out.with_extension("manifest.part"));
    let written = std::fs::write(&xml_tmp, am_core::model::write_project(&scene))
        .and_then(|_| std::fs::write(&manifest_tmp, manifest.trim_end()))
        .map_err(|e| e.to_string())
        .and_then(|_| {
            let mut entries: Vec<(String, std::path::PathBuf)> = names.iter().map(|n| (n.clone(), media.join(n))).collect();
            entries.push(("project.xml".into(), xml_tmp.clone()));
            entries.push(("manifest.txt".into(), manifest_tmp.clone()));
            crate::backup::write_entries(&entries, out)
        });
    let _ = std::fs::remove_file(&xml_tmp);
    let _ = std::fs::remove_file(&manifest_tmp);
    written.map(|_| names.len())
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::write::DeflateEncoder;
    use std::io::Write;

    /// A zip as Java writes it: local headers without sizes, which only the directory carries.
    fn zip(files: &[(&str, &[u8], bool)]) -> Vec<u8> {
        let (mut out, mut dir) = (Vec::new(), Vec::new());
        for &(name, data, deflate) in files {
            let body = if deflate {
                let mut e = DeflateEncoder::new(Vec::new(), flate2::Compression::default());
                e.write_all(data).unwrap();
                e.finish().unwrap()
            } else {
                data.to_vec()
            };
            let method: u16 = if deflate { 8 } else { 0 };
            let at = out.len() as u32;
            out.extend(0x0403_4b50u32.to_le_bytes());
            out.extend([20, 0, 8, 0]);
            out.extend(method.to_le_bytes());
            out.extend([0; 16]);
            out.extend((name.len() as u16).to_le_bytes());
            out.extend([0, 0]);
            out.extend(name.as_bytes());
            out.extend(&body);
            dir.extend(0x0201_4b50u32.to_le_bytes());
            dir.extend([20, 0, 20, 0, 8, 0]);
            dir.extend(method.to_le_bytes());
            dir.extend([0; 8]);
            dir.extend((body.len() as u32).to_le_bytes());
            dir.extend((data.len() as u32).to_le_bytes());
            dir.extend((name.len() as u16).to_le_bytes());
            dir.extend([0; 12]);
            dir.extend(at.to_le_bytes());
            dir.extend(name.as_bytes());
        }
        let dir_at = out.len() as u32;
        let n = files.len() as u16;
        out.extend(&dir);
        out.extend(0x0605_4b50u32.to_le_bytes());
        out.extend([0; 4]);
        out.extend(n.to_le_bytes());
        out.extend(n.to_le_bytes());
        out.extend((dir.len() as u32).to_le_bytes());
        out.extend(dir_at.to_le_bytes());
        out.extend([0, 0]);
        out
    }

    #[test]
    fn writes_a_package_am_can_map() {
        let dir = std::env::temp_dir().join(format!("am-package-write-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let media = dir.join("media");
        std::fs::create_dir_all(&media).unwrap();
        std::fs::write(media.join("a.png"), b"png bytes").unwrap();
        std::fs::write(media.join("x.wav"), vec![3u8; 4000]).unwrap();
        let xml = r#"<scene width="8" height="8" fps="30" totalTime="10000"><media uri="amproj:a.png" type="image/png" /><shape id="1" startTime="0" endTime="10000" fillType="media" fillImage="amproj:a.png" /><audio id="2" startTime="0" endTime="10000" src="am:x.wav" outTime="10000" /><audio id="3" startTime="0" endTime="10000" src="am:gone.wav" outTime="10000" /></scene>"#;
        let pkg = dir.join("p.amproj");
        assert_eq!(write(xml, &media, &pkg, &HashMap::new()).unwrap(), 2);

        let back = dir.join("back");
        let projects = unpack(&pkg, &back).unwrap();
        assert_eq!(projects.len(), 1);
        assert_eq!(std::fs::read(back.join("x.wav")).unwrap(), vec![3u8; 4000]);
        let out = String::from_utf8(projects[0].1.clone()).unwrap();
        assert!(out.contains(r#"src="amproj:x.wav""#) && out.contains(r#"src="am:gone.wav""#), "{out}");
        let doc = am_core::Document::parse(out.as_bytes()).unwrap();
        let scene = am_core::model::read_project(&doc).unwrap().0;

        let mut f = File::open(&pkg).unwrap();
        let entries = entries(&mut f).unwrap();
        let m = entries.iter().find(|e| e.name == "manifest.txt").unwrap();
        let mut manifest = String::new();
        open(&mut f, m).unwrap().read_to_string(&mut manifest).unwrap();
        // Each manifest hash is the sig of the scene's entry for the same file, as AM matches them.
        assert_eq!(manifest.lines().count(), 2);
        for line in manifest.lines() {
            let (sig, name) = line.split_once(':').unwrap();
            let entry = scene.media.iter().find(|m| m.uri == format!("amproj:{name}")).unwrap();
            assert_eq!(entry.sig.as_deref(), Some(sig));
        }
        assert_eq!(scene.media.iter().find(|m| m.uri == "amproj:a.png").unwrap().mime.as_deref(), Some("image/png"));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn gallery_copies_go_to_am_and_come_back_as_packaged_files() {
        let dir = std::env::temp_dir().join(format!("am-package-device-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let media = dir.join("media");
        std::fs::create_dir_all(&media).unwrap();
        std::fs::write(media.join("a.png"), b"png bytes").unwrap();
        std::fs::write(media.join("x.wav"), vec![3u8; 40]).unwrap();
        let xml = r#"<scene width="8" height="8" fps="30" totalTime="10000"><shape id="1" startTime="0" endTime="10000" fillType="media" fillImage="amproj:a.png" /><audio id="2" startTime="0" endTime="10000" src="amproj:x.wav" outTime="10000" /></scene>"#;
        let pkg = dir.join("p.amproj");
        let device = HashMap::from([("a.png".to_string(), "content://media/external/images/media/7".to_string())]);
        assert_eq!(write(xml, &media, &pkg, &device).unwrap(), 2);

        // AM reads the XML only: it names the gallery copy, and the file stays in the package.
        let mut f = File::open(&pkg).unwrap();
        let entries = entries(&mut f).unwrap();
        assert!(entries.iter().any(|e| e.name == "a.png"));
        let e = entries.iter().find(|e| e.name == "project.xml").unwrap();
        let mut sent = String::new();
        open(&mut f, e).unwrap().read_to_string(&mut sent).unwrap();
        assert!(sent.contains(r#"fillImage="content://media/external/images/media/7""#), "{sent}");
        assert!(sent.contains(r#"src="amproj:x.wav""#), "{sent}");

        let projects = unpack(&pkg, &dir.join("back")).unwrap();
        let back = String::from_utf8(projects[0].1.clone()).unwrap();
        assert!(back.contains(r#"fillImage="amproj:a.png""#) && !back.contains("content://"), "{back}");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn unpacks_media_and_returns_the_xml() {
        let dir = std::env::temp_dir().join(format!("am-package-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let pkg = dir.join("p.amproj");
        let clip = vec![7u8; 5000];
        std::fs::write(&pkg, zip(&[
            ("clip.mp4", &clip, true),
            ("../escape.png", b"x", false),
            ("b.xml", b"<scene/>", true),
            ("manifest.txt", b"ABC:clip.mp4", false),
            ("a.xml", b"<scene title=\"2\"/>", false),
        ]))
        .unwrap();
        let media = dir.join("media");
        // Every project, in the package's order.
        assert_eq!(unpack(&pkg, &media).unwrap(), [("b.xml".to_string(), b"<scene/>".to_vec()), ("a.xml".to_string(), b"<scene title=\"2\"/>".to_vec())]);
        assert_eq!(std::fs::read(media.join("clip.mp4")).unwrap(), clip);
        assert!(!dir.join("escape.png").exists() && !media.join("manifest.txt").exists());
        std::fs::write(&pkg, b"<scene/>").unwrap();
        assert!(unpack(&pkg, &media).unwrap_err().contains("not a project package"));
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
