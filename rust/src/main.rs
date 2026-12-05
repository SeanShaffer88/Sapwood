mod json;
mod scan;

use scan::ScanResult;
use std::fs;
use std::path::PathBuf;
use std::process::exit;

const USAGE: &str = "sapwood-rs 0.1.0 - read-only disk-usage scanner (headless)

USAGE:
    sapwood-rs --root <PATH> [--snapshot-path <FILE>] [--keyword-file <FILE>]

OPTIONS:
    --root <PATH>            Folder to scan (required)
    --snapshot-path <FILE>   Also write the JSON summary to this file
    --keyword-file <FILE>    One keyword per line; names are matched (case-insensitive)
    -h, --help               Show this help

Output: one JSON summary on stdout. The scan is read-only and never follows links.";

fn summary_json(root: &str, state: &str, r: &ScanResult, elapsed_ms: u128, snapshot_path: Option<&str>) -> String {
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
    format!(
        "{{\"root\":{},\"state\":{},\"logicalBytes\":{},\"fileCount\":{},\"folderCount\":{},\"issueCount\":{},\"bytesOlderThanOneYear\":{},\"elapsedMs\":{},\"filesPerSecond\":{:.1},\"extensions\":[{}],\"keywordFolderHits\":{{{}}},\"keywordFileHits\":{{{}}},\"snapshotPath\":{}}}",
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
        snap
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
    if !root.is_dir() {
        println!(
            "{}",
            summary_json(&root.to_string_lossy(), "FailedBeforeStart", &ScanResult::default(), 0, None)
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
    let output = summary_json(&root.to_string_lossy(), state, &result, elapsed.as_millis(), snap_str.as_deref());
    if let Some(p) = &snapshot {
        if let Err(e) = fs::write(p, &output) {
            eprintln!("Cannot write snapshot {}: {}", p.display(), e);
            exit(1);
        }
    }
    println!("{}", output);
}
