mod json;
mod scan;

use scan::{is_link, ScanResult};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::exit;

const USAGE: &str = "sapwood-rs 0.1.0 - read-only disk-usage scanner (headless)

USAGE:
    sapwood-rs --root <PATH> [--snapshot-path <FILE>] [--keyword-file <FILE>]

OPTIONS:
    --root <PATH>            Folder to scan (required)
    --snapshot-path <FILE>   Also write the JSON summary to this file
    --keyword-file <FILE>    One keyword per line; names are matched (case-insensitive)
    -h, --help               Show this help

Output: one JSON summary on stdout. The scan is read-only and never follows
links. A --root that is itself a link is rejected with FailedBeforeStart rather
than resolved to its target.";

/// Decides whether a scan can start at `root`, before anything is traversed.
///
/// Returns `Err(reason)` with an operator-facing message when the scan must not
/// start: the root is missing or inaccessible, is a link, or is a file. The
/// link case matters because `Path::is_dir()` follows links, so gating on it
/// would scan a link's target and contradict the documented guarantee.
fn classify_root(root: &Path) -> Result<(), String> {
    let md = match fs::symlink_metadata(root) {
        Ok(md) => md,
        Err(err) => return Err(format!("Scan root was not found or is not accessible: {}", err)),
    };

    if is_link(&md) {
        return Err(String::from(
            "Scan root is a link (symbolic link, junction, or mount point). Sapwood never \
             follows links, so point --root at the real folder instead of the link.",
        ));
    }

    if !md.is_dir() {
        return Err(String::from("Scan root must be a directory, not a file."));
    }

    Ok(())
}

fn summary_json(
    root: &str,
    state: &str,
    r: &ScanResult,
    elapsed_ms: u128,
    failure_reason: Option<&str>,
    snapshot_path: Option<&str>,
) -> String {
    let secs = elapsed_ms as f64 / 1000.0;
    let files_per_sec = if secs > 0.0 { r.file_count as f64 / secs } else { 0.0 };
    let mut ext: Vec<(&String, &(u64, u64))> = r.extensions.iter().collect();
    ext.sort_by(|a, b| b.1 .0.cmp(&a.1 .0).then_with(|| a.0.cmp(b.0)));
    let ext_json: Vec<String> = ext
        .iter()
        .take(20)
        .map(|(e, (bytes, count))| format!("{{\"extension\":{},\"bytes\":{},\"files\":{}}}", json::quote(e), bytes, count))
        .collect();
    let kw_folder: Vec<String> = r
        .keyword_folder_hits
        .iter()
        .map(|(k, v)| format!("{}:{}", json::quote(k), v))
        .collect();
    let kw_file: Vec<String> = r
        .keyword_file_hits
        .iter()
        .map(|(k, v)| format!("{}:{}", json::quote(k), v))
        .collect();
    let snap = match snapshot_path {
        Some(p) => json::quote(p),
        None => "null".to_string(),
    };
    let reason = match failure_reason {
        Some(text) => json::quote(text),
        None => "null".to_string(),
    };
    format!(
        "{{\"root\":{},\"state\":{},\"logicalBytes\":{},\"fileCount\":{},\"folderCount\":{},\"issueCount\":{},\"bytesOlderThanOneYear\":{},\"elapsedMs\":{},\"filesPerSecond\":{:.1},\"extensions\":[{}],\"keywordFolderHits\":{{{}}},\"keywordFileHits\":{{{}}},\"snapshotPath\":{},\"failureReason\":{}}}",
        json::quote(root),
        json::quote(state),
        r.logical_bytes,
        r.file_count,
        r.folder_count,
        r.issue_count,
        r.bytes_older_than_1y,
        elapsed_ms,
        files_per_sec,
        ext_json.join(","),
        kw_folder.join(","),
        kw_file.join(","),
        snap,
        reason
    )
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut root: Option<PathBuf> = None;
    let mut snapshot: Option<PathBuf> = None;
    let mut keyword_file: Option<PathBuf> = None;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--root" | "-RootPath" => {
                i += 1;
                root = args.get(i).map(PathBuf::from);
            }
            "--snapshot-path" | "-SnapshotPath" => {
                i += 1;
                snapshot = args.get(i).map(PathBuf::from);
            }
            "--keyword-file" | "-KeywordFile" => {
                i += 1;
                keyword_file = args.get(i).map(PathBuf::from);
            }
            "-h" | "--help" => {
                println!("{}", USAGE);
                return;
            }
            other => {
                eprintln!("Unknown argument: {}", other);
                eprintln!("{}", USAGE);
                exit(2);
            }
        }
        i += 1;
    }
    let root = match root {
        Some(r) => r,
        None => {
            eprintln!("--root is required");
            eprintln!("{}", USAGE);
            exit(2);
        }
    };
    if let Err(reason) = classify_root(&root) {
        eprintln!("{}", reason);
        println!(
            "{}",
            summary_json(
                &root.to_string_lossy(),
                "FailedBeforeStart",
                &ScanResult::default(),
                0,
                Some(&reason),
                None
            )
        );
        exit(1);
    }
    let keywords: Vec<String> = match &keyword_file {
        Some(p) => match fs::read_to_string(p) {
            Ok(text) => text
                .lines()
                .map(|l| l.trim().to_lowercase())
                .filter(|l| !l.is_empty())
                .collect(),
            Err(e) => {
                eprintln!("Cannot read keyword file {}: {}", p.display(), e);
                exit(2);
            }
        },
        None => Vec::new(),
    };
    let (result, elapsed) = scan::scan(&root, &keywords);
    let state = if result.issue_count > 0 { "CompletedWithIssues" } else { "Completed" };
    let snap_str = snapshot.as_ref().map(|p| p.to_string_lossy().into_owned());
    let output = summary_json(&root.to_string_lossy(), state, &result, elapsed.as_millis(), None, snap_str.as_deref());
    if let Some(p) = &snapshot {
        if let Err(e) = fs::write(p, &output) {
            eprintln!("Cannot write snapshot {}: {}", p.display(), e);
            exit(1);
        }
    }
    println!("{}", output);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "sapwood-rs-main-test-{}-{}",
            std::process::id(),
            tag
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn directory_root_is_accepted_file_and_missing_roots_are_rejected() {
        let dir = scratch("kinds");
        fs::write(dir.join("f.txt"), vec![0u8; 4]).unwrap();
        assert!(classify_root(&dir).is_ok());
        let file_reason = classify_root(&dir.join("f.txt")).unwrap_err();
        assert!(
            file_reason.contains("must be a directory"),
            "unexpected reason: {}",
            file_reason
        );
        let missing_reason = classify_root(&dir.join("absent")).unwrap_err();
        assert!(
            missing_reason.contains("not found or is not accessible"),
            "unexpected reason: {}",
            missing_reason
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn link_root_is_rejected_instead_of_followed() {
        let dir = scratch("linkroot");
        fs::create_dir_all(dir.join("real")).unwrap();
        fs::write(dir.join("real/a.txt"), vec![0u8; 4]).unwrap();
        std::os::unix::fs::symlink(dir.join("real"), dir.join("link")).unwrap();

        assert!(classify_root(&dir.join("real")).is_ok());
        let reason = classify_root(&dir.join("link")).unwrap_err();
        assert!(
            reason.contains("is a link"),
            "expected a link rejection, got: {}",
            reason
        );
        // The link is rejected before traversal, and scan() refuses it too, so
        // the target's contents are never counted.
        let (r, _) = scan::scan(&dir.join("link"), &[]);
        assert_eq!(r.file_count, 0, "link root must not yield files");
        assert_eq!(r.folder_count, 0, "link root must not yield folders");
        assert_eq!(r.logical_bytes, 0, "link root must not yield bytes");
        assert_eq!(r.issue_count, 1, "link root must be reported as an issue");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn failed_before_start_summary_carries_the_reason() {
        let dir = scratch("reason");
        let reason = classify_root(&dir.join("absent")).unwrap_err();
        let out = summary_json(
            &dir.to_string_lossy(),
            "FailedBeforeStart",
            &ScanResult::default(),
            0,
            Some(&reason),
            None,
        );
        assert!(out.contains("\"state\":\"FailedBeforeStart\""), "{}", out);
        assert!(out.contains("\"failureReason\":"), "{}", out);
        assert!(out.contains(&json::quote(&reason)), "{}", out);
        let ok = summary_json(
            &dir.to_string_lossy(),
            "Completed",
            &ScanResult::default(),
            0,
            None,
            None,
        );
        assert!(ok.contains("\"failureReason\":null"), "{}", ok);
        let _ = fs::remove_dir_all(&dir);
    }
}
