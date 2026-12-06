use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

pub const ONE_YEAR_SECS: u64 = 365 * 24 * 60 * 60;

#[derive(Default)]
pub struct ScanResult {
    pub logical_bytes: u64,
    pub file_count: u64,
    pub folder_count: u64,
    pub issue_count: u64,
    pub bytes_older_than_1y: u64,
    pub extensions: BTreeMap<String, (u64, u64)>,
    pub keyword_folder_hits: BTreeMap<String, u64>,
    pub keyword_file_hits: BTreeMap<String, u64>,
}

/// Reports whether a path is a link, without resolving it.
///
/// Callers pass metadata from `symlink_metadata` or `DirEntry::metadata`,
/// neither of which follows links, so this sees the link itself.
///
/// On Windows, junctions and mount points are reparse points that
/// `is_symlink()` does not report as symlinks, so directory reparse points are
/// treated as links too — that keeps "never follows links" true for the whole
/// Windows link vocabulary. *File* reparse points are deliberately excluded:
/// those are Data Deduplication or Cloud Files placeholders whose `len()` is
/// the real logical size, and the PowerShell edition counts them (flagged
/// `NonLinkReparse`) rather than skipping them.
pub fn is_link(md: &fs::Metadata) -> bool {
    if md.file_type().is_symlink() {
        return true;
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        // Win32 file attributes: reparse point 0x400, directory 0x10.
        const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
        const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;
        let attrs = md.file_attributes();
        let reparse = attrs & FILE_ATTRIBUTE_REPARSE_POINT != 0;
        if reparse && attrs & FILE_ATTRIBUTE_DIRECTORY != 0 {
            return true;
        }
    }
    false
}

/// Records name matches for one entry that the scan actually counted.
///
/// The caller decides the entry's fate first: links and unreadable entries are
/// skipped before this runs, so a skipped entry can never contribute a keyword
/// hit, and a link can never be attributed to the file or folder bucket. An
/// empty keyword list is a no-op.
fn count_keyword_hits(name: &str, keywords: &[String], hits: &mut BTreeMap<String, u64>) {
    for kw in keywords {
        if name.contains(kw.as_str()) {
            *hits.entry(kw.clone()).or_insert(0) += 1;
        }
    }
}

pub fn scan(root: &Path, keywords: &[String]) -> (ScanResult, Duration) {
    let start = Instant::now();
    let scan_start = SystemTime::now();
    let mut result = ScanResult::default();
    // Defense in depth: a link root is skipped like any other link, so a caller
    // that reaches scan() directly (a GUI over this core, say) cannot be
    // tricked into traversing a link's target. `main` reports the friendlier
    // operator-facing reason through classify_root before getting here.
    if fs::symlink_metadata(root).is_ok_and(|md| is_link(&md)) {
        result.issue_count += 1;
        return (result, start.elapsed());
    }
    let mut stack: Vec<PathBuf> = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let entries = match fs::read_dir(&dir) {
            Ok(e) => e,
            Err(_) => {
                result.issue_count += 1;
                continue;
            }
        };
        // `ReadDir` yields `io::Result<DirEntry>`: an entry can still fail to be
        // read after the directory handle opened (sharing violation, ACL change,
        // or the entry disappearing mid-scan). Those failures are counted as
        // issues rather than dropped, so totals never silently understate a
        // partial scan while `issue_count` reports the run as clean.
        for entry_result in entries {
            let entry = match entry_result {
                Ok(e) => e,
                Err(_) => {
                    result.issue_count += 1;
                    continue;
                }
            };
            // `DirEntry::metadata` does not traverse links, so `file_type()`
            // below reports the link itself and never its target.
            let md = match entry.metadata() {
                Ok(m) => m,
                Err(_) => {
                    result.issue_count += 1;
                    continue;
                }
            };
            let lowered = entry.file_name().to_string_lossy().to_lowercase();
            if is_link(&md) {
                // Symbolic link, and on Windows also a junction or mount point.
                // Never traversed, never counted in the totals.
                result.issue_count += 1;
                continue;
            }
            let ft = md.file_type();
            if ft.is_dir() {
                result.folder_count += 1;
                count_keyword_hits(&lowered, keywords, &mut result.keyword_folder_hits);
                stack.push(entry.path());
            } else if ft.is_file() {
                result.file_count += 1;
                result.logical_bytes += md.len();
                if let Ok(modified) = md.modified() {
                    if let Ok(age) = scan_start.duration_since(modified) {
                        if age.as_secs() >= ONE_YEAR_SECS {
                            result.bytes_older_than_1y += md.len();
                        }
                    }
                }
                let ext = Path::new(&lowered)
                    .extension()
                    .map(|e| e.to_string_lossy().to_lowercase())
                    .unwrap_or_default();
                let slot = result.extensions.entry(ext).or_insert((0, 0));
                slot.0 += md.len();
                slot.1 += 1;
                count_keyword_hits(&lowered, keywords, &mut result.keyword_file_hits);
            }
        }
    }
    (result, start.elapsed())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("sapwood-rs-test-{}-{}", std::process::id(), tag));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("sub/deep")).unwrap();
        fs::write(dir.join("a.txt"), vec![0u8; 10]).unwrap();
        fs::write(dir.join("sub/b.bin"), vec![0u8; 20]).unwrap();
        fs::write(dir.join("sub/deep/c.txt"), vec![0u8; 5]).unwrap();
        dir
    }

    #[test]
    fn totals_and_extensions() {
        let dir = fixture("totals");
        let (r, _) = scan(&dir, &[]);
        assert_eq!(r.file_count, 3);
        assert_eq!(r.folder_count, 2);
        assert_eq!(r.logical_bytes, 35);
        assert_eq!(r.extensions.get("txt").unwrap().0, 15);
        assert_eq!(r.extensions.get("txt").unwrap().1, 2);
        assert_eq!(r.extensions.get("bin").unwrap().1, 1);
        assert_eq!(r.issue_count, 0);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn keywords_match_names_case_insensitively() {
        let dir = fixture("kw");
        let kws = vec!["a".to_string(), "deep".to_string()];
        let (r, _) = scan(&dir, &kws);
        assert_eq!(r.keyword_file_hits.get("a"), Some(&1));
        assert_eq!(r.keyword_folder_hits.get("deep"), Some(&1));
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn symlinks_are_skipped_and_counted_as_issues() {
        let dir = fixture("link");
        std::os::unix::fs::symlink(dir.join("a.txt"), dir.join("link.txt")).unwrap();
        let (r, _) = scan(&dir, &[]);
        assert_eq!(r.file_count, 3);
        assert_eq!(r.logical_bytes, 35);
        assert_eq!(r.issue_count, 1);
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn skipped_links_never_produce_keyword_hits() {
        let dir = fixture("kwlink");
        // A link whose name matches a keyword. It is skipped and counted as an
        // issue, so it must not also be reported as a file hit.
        std::os::unix::fs::symlink(dir.join("a.txt"), dir.join("backup_old.zip")).unwrap();
        let kws = vec!["backup".to_string(), "old".to_string()];
        let (r, _) = scan(&dir, &kws);
        assert_eq!(r.file_count, 3);
        assert_eq!(r.logical_bytes, 35);
        assert_eq!(r.issue_count, 1);
        assert!(
            r.keyword_file_hits.is_empty(),
            "skipped link produced file hits: {:?}",
            r.keyword_file_hits
        );
        assert!(
            r.keyword_folder_hits.is_empty(),
            "skipped link produced folder hits: {:?}",
            r.keyword_folder_hits
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn link_root_is_not_traversed() {
        let dir = fixture("linkroot");
        std::os::unix::fs::symlink(dir.join("sub"), dir.join("sub-link")).unwrap();
        // Scanning through a link must not reach the real contents behind it.
        let (r, _) = scan(&dir.join("sub-link"), &[]);
        assert_eq!(r.file_count, 0);
        assert_eq!(r.folder_count, 0);
        assert_eq!(r.logical_bytes, 0);
        assert_eq!(r.issue_count, 1);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn keyword_hits_still_land_in_the_right_bucket() {
        let dir = fixture("kwbucket");
        let kws = vec!["deep".to_string(), "c.".to_string()];
        let (r, _) = scan(&dir, &kws);
        // "deep" names a folder only; "c." names a file only.
        assert_eq!(r.keyword_folder_hits.get("deep"), Some(&1));
        assert_eq!(r.keyword_file_hits.get("deep"), None);
        assert_eq!(r.keyword_file_hits.get("c."), Some(&1));
        assert_eq!(r.keyword_folder_hits.get("c."), None);
        let _ = fs::remove_dir_all(&dir);
    }
}
