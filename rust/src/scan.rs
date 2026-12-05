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

pub fn scan(root: &Path, keywords: &[String]) -> (ScanResult, Duration) {
    let start = Instant::now();
    let scan_start = SystemTime::now();
    let mut result = ScanResult::default();
    let mut stack: Vec<PathBuf> = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let entries = match fs::read_dir(&dir) {
            Ok(e) => e,
            Err(_) => {
                result.issue_count += 1;
                continue;
            }
        };
        for entry in entries.flatten() {
            let md = match entry.metadata() {
                Ok(m) => m,
                Err(_) => {
                    result.issue_count += 1;
                    continue;
                }
            };
            let lowered = entry.file_name().to_string_lossy().to_lowercase();
            if !keywords.is_empty() {
                for kw in keywords {
                    if lowered.contains(kw.as_str()) {
                        let map = if md.is_dir() {
                            &mut result.keyword_folder_hits
                        } else {
                            &mut result.keyword_file_hits
                        };
                        *map.entry(kw.clone()).or_insert(0) += 1;
                    }
                }
            }
            let ft = md.file_type();
            if ft.is_symlink() {
                result.issue_count += 1;
                continue;
            }
            if ft.is_dir() {
                result.folder_count += 1;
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
}
