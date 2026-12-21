//! File manager: browse, create folders, rename, move, copy and delete (to a trash folder)
//! inside three roots: DATA_DIR/uploads, MUSIC_DIR (only when it is writable) and DATA_DIR/trash.
//!
//! Every path is a root id plus a relative path. Relative paths are refused when absolute or
//! containing `..`, `.`, NUL, empty or hidden segments; the result is canonicalized and must stay
//! inside the root (links can't escape). Copies and deletes never follow links, targets are never
//! overwritten (409). Moves keep library track ids: `tracks.path` is updated right here.
use super::library::{check_name, is_format_char, is_writable};
use super::{enc, fmt_bytes, fmt_time, render, Admin, Ctx, FlashQ, PageResult};
use crate::config::Config;
use crate::db::now;
use crate::scanner;
use crate::state::AppState;
use askama::Template;
use axum::extract::{Query, RawForm, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use mesic_core::Id;
use serde::Deserialize;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

/// Most entries listed in one folder / offered as destinations.
const MAX_LIST: usize = 5000;
const MAX_DESTS: usize = 2000;
/// Deepest folder tree copied or moved across file systems.
const MAX_DEPTH: usize = 64;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum Root {
    Uploads,
    Music,
    Trash,
}

const ROOTS: [Root; 3] = [Root::Uploads, Root::Music, Root::Trash];

impl Root {
    pub fn parse(s: &str) -> Option<Root> {
        ROOTS.into_iter().find(|r| r.id() == s)
    }
    pub fn id(self) -> &'static str {
        match self {
            Root::Uploads => "uploads",
            Root::Music => "music",
            Root::Trash => "trash",
        }
    }
    pub fn label(self) -> &'static str {
        match self {
            Root::Uploads => "Uploads",
            Root::Music => "Music folder",
            Root::Trash => "Trash",
        }
    }
    pub fn path(self, c: &Config) -> PathBuf {
        match self {
            Root::Uploads => c.uploads_dir(),
            Root::Music => c.music_dir.clone(),
            Root::Trash => c.trash_dir(),
        }
    }
    /// Indexed by the scanner (tracks live here).
    pub fn scanned(self) -> bool {
        self != Root::Trash
    }
    /// Uploads and trash are always ours; MUSIC_DIR may be a read-only mount.
    pub fn writable(self, c: &Config) -> bool {
        match self {
            Root::Music => is_writable(&c.music_dir),
            _ => true,
        }
    }
}

#[derive(Debug, PartialEq)]
pub(crate) enum FsError {
    Bad(String),
    NotFound(String),
    Conflict(String),
    ReadOnly(String),
    Io(String),
}

impl FsError {
    pub fn status(&self) -> StatusCode {
        match self {
            FsError::Bad(_) => StatusCode::BAD_REQUEST,
            FsError::NotFound(_) => StatusCode::NOT_FOUND,
            FsError::Conflict(_) => StatusCode::CONFLICT,
            FsError::ReadOnly(_) => StatusCode::FORBIDDEN,
            FsError::Io(_) => StatusCode::INTERNAL_SERVER_ERROR,
        }
    }
    pub fn msg(&self) -> &str {
        match self {
            FsError::Bad(m)
            | FsError::NotFound(m)
            | FsError::Conflict(m)
            | FsError::ReadOnly(m)
            | FsError::Io(m) => m,
        }
    }
}

fn bad(m: &str) -> FsError {
    FsError::Bad(m.into())
}

impl From<io::Error> for FsError {
    fn from(e: io::Error) -> Self {
        match e.kind() {
            io::ErrorKind::AlreadyExists => FsError::Conflict("the target already exists".into()),
            io::ErrorKind::NotFound => FsError::NotFound("no such file or folder".into()),
            io::ErrorKind::InvalidInput => FsError::Bad(e.to_string()),
            _ => FsError::Io(e.to_string()),
        }
    }
}

/// Splits and validates a relative path ("" = the root itself).
pub(crate) fn split_rel(rel: &str) -> Result<Vec<&str>, FsError> {
    if rel.is_empty() {
        return Ok(Vec::new());
    }
    if rel.starts_with('/') || rel.starts_with('\\') {
        return Err(bad("absolute paths are not allowed"));
    }
    if rel.contains('\0') {
        return Err(bad("invalid character in path"));
    }
    rel.split('/')
        .map(|seg| match seg {
            "" => Err(bad("empty path segment")),
            "." | ".." => Err(bad("relative path segments are not allowed")),
            s if s.starts_with('.') => Err(bad("hidden files are not managed here")),
            s if s.len() > 255 || s.chars().any(|c| c.is_control() || is_format_char(c)) => {
                Err(bad("invalid file name in path"))
            }
            s => Ok(s),
        })
        .collect()
}

/// An existing file or folder inside a root.
#[derive(Debug, Clone)]
pub(crate) struct Entry {
    pub root: Root,
    /// Validated relative path ("" for the root).
    pub rel: String,
    /// Configured root + rel: the path the scanner stores in `tracks.path`.
    pub logical: PathBuf,
    /// Canonical parent + name: the entry itself (a link is the link, not its target).
    pub entry: PathBuf,
    /// Fully resolved path (inside the root).
    pub target: PathBuf,
}

impl Entry {
    pub fn is_dir(&self) -> bool {
        self.target.is_dir()
    }
    fn is_link(&self) -> bool {
        fs::symlink_metadata(&self.entry).is_ok_and(|m| m.file_type().is_symlink())
    }
}

fn real_root(cfg: &Config, root: Root) -> Result<PathBuf, FsError> {
    let p = root.path(cfg);
    if root != Root::Music {
        let _ = fs::create_dir_all(&p);
    }
    p.canonicalize()
        .map_err(|_| FsError::NotFound(format!("{} is not available", root.label())))
}

fn canon(p: &Path) -> Result<PathBuf, FsError> {
    p.canonicalize().map_err(|e| match e.kind() {
        io::ErrorKind::NotFound => FsError::NotFound("no such file or folder".into()),
        _ => bad("the path cannot be resolved (broken or looping link)"),
    })
}

/// Resolves `rel` in `root`; it must exist and stay inside the root (also through links).
pub(crate) fn resolve(cfg: &Config, root: Root, rel: &str) -> Result<Entry, FsError> {
    let segs = split_rel(rel)?;
    let real = real_root(cfg, root)?;
    let logical = segs.iter().fold(root.path(cfg), |p, s| p.join(s));
    let Some((name, parents)) = segs.split_last() else {
        return Ok(Entry {
            root,
            rel: String::new(),
            logical,
            entry: real.clone(),
            target: real,
        });
    };
    let parent = canon(&parents.iter().fold(real.clone(), |p, s| p.join(s)))?;
    if !parent.starts_with(&real) {
        return Err(bad("the path leads outside the folder"));
    }
    let entry = parent.join(name);
    fs::symlink_metadata(&entry).map_err(|_| FsError::NotFound("no such file or folder".into()))?;
    let target = canon(&entry)?;
    if !target.starts_with(&real) {
        return Err(bad("the link leads outside the folder"));
    }
    Ok(Entry {
        root,
        rel: segs.join("/"),
        logical,
        entry,
        target,
    })
}

/// Like [`resolve`], for a folder.
pub(crate) fn resolve_dir(cfg: &Config, root: Root, rel: &str) -> Result<Entry, FsError> {
    let e = resolve(cfg, root, rel)?;
    if !e.is_dir() {
        return Err(bad("not a folder"));
    }
    Ok(e)
}

/// The child `name` of folder `dir`, which must not exist yet.
pub(crate) fn child(dir: &Entry, name: &str) -> Result<Entry, FsError> {
    let entry = dir.target.join(name);
    if fs::symlink_metadata(&entry).is_ok() {
        return Err(FsError::Conflict(format!(
            "“{name}” already exists in the destination; nothing was overwritten"
        )));
    }
    Ok(Entry {
        root: dir.root,
        rel: if dir.rel.is_empty() {
            name.to_string()
        } else {
            format!("{}/{name}", dir.rel)
        },
        logical: dir.logical.join(name),
        target: entry.clone(),
        entry,
    })
}

// ---------- file system operations (blocking) ----------

/// Renames without ever replacing an existing target.
pub(crate) fn rename_noreplace(from: &Path, to: &Path) -> io::Result<()> {
    #[cfg(target_os = "linux")]
    {
        use std::os::unix::ffi::OsStrExt;
        let (a, b) = (
            std::ffi::CString::new(from.as_os_str().as_bytes())?,
            std::ffi::CString::new(to.as_os_str().as_bytes())?,
        );
        // SAFETY: valid NUL-terminated paths.
        let r = unsafe {
            libc::renameat2(
                libc::AT_FDCWD,
                a.as_ptr(),
                libc::AT_FDCWD,
                b.as_ptr(),
                libc::RENAME_NOREPLACE,
            )
        };
        if r == 0 {
            return Ok(());
        }
        let e = io::Error::last_os_error();
        // File systems without RENAME_NOREPLACE: check, then rename.
        if !matches!(e.raw_os_error(), Some(libc::EINVAL) | Some(libc::ENOSYS)) {
            return Err(e);
        }
    }
    if fs::symlink_metadata(to).is_ok() {
        return Err(io::Error::from(io::ErrorKind::AlreadyExists));
    }
    fs::rename(from, to)
}

/// Moves a file or folder; across file systems (EXDEV) it copies, syncs, then removes.
pub(crate) fn move_path(from: &Path, to: &Path) -> io::Result<()> {
    match rename_noreplace(from, to) {
        Err(e) if e.raw_os_error() == Some(libc::EXDEV) => move_across(from, to),
        r => r,
    }
}

/// Cross-file-system move: copy (no links followed, nothing overwritten, fsynced), then
/// remove the source. A failed copy leaves the source untouched and removes the partial copy.
pub(crate) fn move_across(from: &Path, to: &Path) -> io::Result<()> {
    copy_tree(from, to)?;
    remove_tree(from)
}

/// Refuses trees with links or special files (and absurd depths) before anything is copied.
fn check_tree(p: &Path, depth: usize) -> io::Result<()> {
    let m = fs::symlink_metadata(p)?;
    let t = m.file_type();
    if t.is_symlink() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!(
                "“{}” is a link; links are not copied",
                p.file_name().unwrap_or_default().to_string_lossy()
            ),
        ));
    }
    if t.is_dir() {
        if depth > MAX_DEPTH {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "folder tree too deep",
            ));
        }
        for e in fs::read_dir(p)? {
            check_tree(&e?.path(), depth + 1)?;
        }
    } else if !t.is_file() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "special files are not copied",
        ));
    }
    Ok(())
}

/// Copies a file or folder tree to `to` (which must not exist). Links are refused, files are
/// created with `create_new` and fsynced, modification times are kept.
pub(crate) fn copy_tree(from: &Path, to: &Path) -> io::Result<()> {
    check_tree(from, 0)?;
    let res = copy_inner(from, to);
    if res.is_err() {
        // Only what we created: `to` did not exist before (create_new / create_dir).
        if !matches!(&res, Err(e) if e.kind() == io::ErrorKind::AlreadyExists) {
            let _ = remove_tree(to);
        }
    }
    res
}

fn copy_inner(from: &Path, to: &Path) -> io::Result<()> {
    let m = fs::symlink_metadata(from)?;
    if m.is_dir() {
        fs::create_dir(to)?;
        for e in fs::read_dir(from)? {
            let e = e?;
            copy_inner(&e.path(), &to.join(e.file_name()))?;
        }
        fs::File::open(to)?.sync_all()?;
    } else {
        let mut src = fs::File::open(from)?;
        let mut dst = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(to)?;
        io::copy(&mut src, &mut dst)?;
        if let Ok(t) = m.modified() {
            let _ = dst.set_modified(t);
        }
        dst.sync_all()?;
    }
    Ok(())
}

/// Removes a file, link or folder tree without following links.
pub(crate) fn remove_tree(p: &Path) -> io::Result<()> {
    if fs::symlink_metadata(p)?.is_dir() {
        fs::remove_dir_all(p)
    } else {
        fs::remove_file(p)
    }
}

// ---------- library consistency ----------

/// Library tracks at `p` or below it.
const UNDER: &str = "(path = ?1 OR substr(path, 1, ?2) = ?3)";

fn under_binds(p: &Path) -> Option<(String, i64, String)> {
    let s = p.to_str()?.to_string();
    let n = s.chars().count() as i64 + 1;
    let pre = format!("{s}/");
    Some((s, n, pre))
}

/// Removes the tracks at/below `p` (moved to the trash).
async fn db_removed(st: &AppState, p: &Path) -> anyhow::Result<u64> {
    let Some((s, n, pre)) = under_binds(p) else {
        return Ok(0);
    };
    let ids: Vec<Id> = sqlx::query_scalar(&format!("SELECT id FROM tracks WHERE {UNDER}"))
        .bind(&s)
        .bind(n)
        .bind(&pre)
        .fetch_all(&st.db)
        .await?;
    for id in &ids {
        sqlx::query("DELETE FROM tracks WHERE id = ?")
            .bind(id)
            .execute(&st.db)
            .await?;
        let _ = crate::transcode::remove_track(st, *id).await;
    }
    sqlx::query(&format!("DELETE FROM scan_skipped WHERE {UNDER}"))
        .bind(&s)
        .bind(n)
        .bind(&pre)
        .execute(&st.db)
        .await?;
    if !ids.is_empty() {
        sqlx::query(
            "DELETE FROM albums WHERE NOT EXISTS (SELECT 1 FROM tracks WHERE album_id = albums.id)",
        )
        .execute(&st.db)
        .await?;
        sqlx::query(
            "DELETE FROM artists WHERE NOT EXISTS (SELECT 1 FROM tracks WHERE artist_id = artists.id) \
             AND NOT EXISTS (SELECT 1 FROM albums WHERE artist_id = artists.id)",
        )
        .execute(&st.db)
        .await?;
    }
    Ok(ids.len() as u64)
}

/// Points the tracks at/below `from` to `to` (same ids, so likes, plays and playlists stay).
async fn db_moved(st: &AppState, from: &Path, to: &Path) -> anyhow::Result<()> {
    let (Some((s, n, pre)), Some(dest)) = (under_binds(from), to.to_str()) else {
        return Ok(());
    };
    // Stale rows at the destination (file already gone, scan pending) would clash.
    db_removed(st, to).await?;
    let mut tx = st.db.begin().await?;
    for table in ["tracks", "scan_skipped"] {
        sqlx::query(&format!(
            "UPDATE {table} SET path = ?4 || substr(path, ?2) WHERE {UNDER}"
        ))
        .bind(&s)
        .bind(n)
        .bind(&pre)
        .bind(dest)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok(())
}

/// Keeps the library in step with a move of `from` to `to`.
async fn after_move(st: &AppState, from: &Entry, to: &Entry) -> anyhow::Result<()> {
    match (from.root.scanned(), to.root.scanned()) {
        (true, true) => db_moved(st, &from.logical, &to.logical).await,
        (true, false) => db_removed(st, &from.logical).await.map(|_| ()),
        // Out of the trash: the scan indexes it as new.
        _ => Ok(()),
    }
}

async fn blocking<T: Send + 'static>(
    f: impl FnOnce() -> Result<T, FsError> + Send + 'static,
) -> Result<T, FsError> {
    tokio::task::spawn_blocking(f)
        .await
        .map_err(|e| FsError::Io(e.to_string()))?
}

// ---------- page ----------

pub(crate) struct RootTab {
    pub id: &'static str,
    pub label: &'static str,
    pub on: bool,
    pub ro: bool,
}

pub(crate) struct FileRow {
    pub name: String,
    pub href: Option<String>,
    pub size: String,
    pub modified: String,
    pub track: Option<Id>,
    pub is_dir: bool,
    /// Lower-case extension of a file ("" for folders), for the type badge.
    pub ext: String,
    /// An audio file the scanner indexes.
    pub audio: bool,
    /// Raw values for client-side sorting.
    pub bytes: u64,
    pub mtime: i64,
}

#[derive(Template)]
#[template(path = "admin/files.html")]
struct FilesPage {
    c: Ctx,
    tabs: Vec<RootTab>,
    root: &'static str,
    root_label: &'static str,
    path: String,
    crumbs: Vec<(String, String)>,
    rows: Vec<FileRow>,
    truncated: bool,
    writable: bool,
    trash: bool,
    music_ro: bool,
    dests: Vec<(String, String)>,
    /// Link to the folder above ("None" at the root).
    up: Option<String>,
    n_dirs: usize,
    n_files: usize,
    n_tracks: usize,
    total: String,
}

#[derive(Deserialize, Default)]
pub(crate) struct FilesQ {
    #[serde(default)]
    root: String,
    #[serde(default)]
    path: String,
    #[serde(flatten)]
    flash: FlashQ,
}

/// The file manager page of the folder holding `path` (a library track path), if it is inside
/// Uploads or the music folder.
pub(crate) fn folder_href(cfg: &Config, path: &str) -> Option<String> {
    let p = Path::new(path);
    [Root::Uploads, Root::Music].into_iter().find_map(|root| {
        let rel = p.strip_prefix(root.path(cfg)).ok()?.parent()?.to_str()?;
        split_rel(rel).ok()?;
        Some(files_href(root, rel))
    })
}

fn files_href(root: Root, rel: &str) -> String {
    if rel.is_empty() {
        format!("/admin/files?root={}", root.id())
    } else {
        format!("/admin/files?root={}&path={}", root.id(), enc(rel))
    }
}

/// (name, is folder, size, mtime)
type Listed = (String, bool, u64, i64);

/// Lists a folder: folders first, then files by name; hidden entries and links leading outside
/// the root are left out.
fn list_dir(dir: &Entry, real_root: &Path) -> Result<(Vec<Listed>, bool), FsError> {
    let mut out = Vec::new();
    let mut truncated = false;
    for e in fs::read_dir(&dir.target)? {
        let Ok(e) = e else { continue };
        let Some(name) = e.file_name().to_str().map(String::from) else {
            continue;
        };
        if name.starts_with('.') {
            continue;
        }
        let p = e.path();
        let Ok(lm) = fs::symlink_metadata(&p) else {
            continue;
        };
        let m = if lm.file_type().is_symlink() {
            match p.canonicalize() {
                Ok(c) if c.starts_with(real_root) => match fs::metadata(&c) {
                    Ok(m) => m,
                    Err(_) => continue,
                },
                _ => continue,
            }
        } else {
            lm
        };
        if out.len() >= MAX_LIST {
            truncated = true;
            break;
        }
        let mtime = m
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        out.push((name, m.is_dir(), m.len(), mtime));
    }
    out.sort_by(|a, b| {
        b.1.cmp(&a.1)
            .then_with(|| a.0.to_lowercase().cmp(&b.0.to_lowercase()))
    });
    Ok((out, truncated))
}

/// Folders of the writable roots, as destination choices ("root/rel").
fn dest_dirs(cfg: &Config) -> Vec<(String, String)> {
    let mut out = Vec::new();
    for root in [Root::Uploads, Root::Music] {
        if !root.writable(cfg) {
            continue;
        }
        let base = root.path(cfg);
        out.push((root.id().to_string(), format!("{} /", root.label())));
        let walk = walkdir::WalkDir::new(&base)
            .follow_links(false)
            .max_depth(6)
            .sort_by_file_name()
            .into_iter()
            .filter_entry(|e| !e.file_name().to_string_lossy().starts_with('.'));
        for e in walk.flatten().skip(1) {
            if out.len() >= MAX_DESTS {
                return out;
            }
            if !e.file_type().is_dir() {
                continue;
            }
            let Some(rel) = e.path().strip_prefix(&base).ok().and_then(|r| r.to_str()) else {
                continue;
            };
            out.push((
                format!("{}/{rel}", root.id()),
                format!("{} / {}", root.label(), rel.replace('/', " / ")),
            ));
        }
    }
    out
}

async fn page(
    st: &AppState,
    a: &Admin,
    root: Root,
    rel: &str,
    msg: Option<(String, bool)>,
) -> Result<Response, FsError> {
    let cfg = st.config.clone();
    let dir = {
        let (c, r) = (cfg.clone(), rel.to_string());
        blocking(move || resolve_dir(&c, root, &r)).await?
    };
    let (listing, dests, music_ro) = {
        let (c, d) = (cfg.clone(), dir.clone());
        blocking(move || {
            let real = real_root(&c, root)?;
            let l = list_dir(&d, &real)?;
            Ok((l, dest_dirs(&c), !Root::Music.writable(&c)))
        })
        .await?
    };
    let ((entries, truncated), dests) = (listing, dests);
    // Which files are library tracks.
    let files: Vec<String> = entries
        .iter()
        .filter(|e| !e.1)
        .filter_map(|e| dir.logical.join(&e.0).to_str().map(String::from))
        .collect();
    let tracks: Vec<(Id, String)> = if root.scanned() && !files.is_empty() {
        sqlx::query_as("SELECT id, path FROM tracks WHERE path IN (SELECT value FROM json_each(?))")
            .bind(serde_json::to_string(&files).unwrap_or_default())
            .fetch_all(&st.db)
            .await
            .map_err(|e| FsError::Io(e.to_string()))?
    } else {
        Vec::new()
    };
    let rows = entries
        .into_iter()
        .map(|(name, is_dir, size, mtime)| {
            let child_rel = if dir.rel.is_empty() {
                name.clone()
            } else {
                format!("{}/{name}", dir.rel)
            };
            let logical = dir.logical.join(&name);
            let ext = if is_dir {
                String::new()
            } else {
                Path::new(&name)
                    .extension()
                    .and_then(|e| e.to_str())
                    .map(|e| e.to_ascii_lowercase())
                    .filter(|e| e.len() <= 5)
                    .unwrap_or_default()
            };
            FileRow {
                is_dir,
                audio: super::library::UPLOAD_EXT.contains(&ext.as_str()),
                ext,
                bytes: if is_dir { 0 } else { size },
                mtime,
                href: is_dir.then(|| files_href(root, &child_rel)),
                track: (!is_dir)
                    .then(|| {
                        tracks
                            .iter()
                            .find(|t| Path::new(&t.1) == logical)
                            .map(|t| t.0)
                    })
                    .flatten(),
                size: if is_dir {
                    String::new()
                } else {
                    fmt_bytes(size as i64)
                },
                modified: fmt_time(Some(mtime)),
                name,
            }
        })
        .collect::<Vec<FileRow>>();
    let n_dirs = rows.iter().filter(|r| r.is_dir).count();
    let n_tracks = rows.iter().filter(|r| r.track.is_some()).count();
    let total = fmt_bytes(rows.iter().map(|r| r.bytes as i64).sum());
    let up = (!dir.rel.is_empty())
        .then(|| files_href(root, dir.rel.rsplit_once('/').map(|(p, _)| p).unwrap_or("")));
    let mut crumbs = vec![(root.label().to_string(), files_href(root, ""))];
    let mut acc = String::new();
    for seg in dir.rel.split('/').filter(|s| !s.is_empty()) {
        if !acc.is_empty() {
            acc.push('/');
        }
        acc.push_str(seg);
        crumbs.push((seg.to_string(), files_href(root, &acc)));
    }
    let (msg, err) = match msg {
        Some((m, e)) => (Some(m), e),
        None => (None, false),
    };
    Ok(render(&FilesPage {
        c: Ctx::with_msg(st, a, "files", msg, err),
        tabs: ROOTS
            .iter()
            .map(|r| RootTab {
                id: r.id(),
                label: r.label(),
                on: *r == root,
                ro: *r == Root::Music && music_ro,
            })
            .collect(),
        root: root.id(),
        root_label: root.label(),
        path: dir.rel.clone(),
        crumbs,
        truncated,
        writable: root.writable(&cfg),
        trash: root == Root::Trash,
        music_ro,
        dests,
        up,
        n_files: rows.len() - n_dirs,
        n_dirs,
        n_tracks,
        total,
        rows,
    }))
}

/// Error response: the folder page with the message (falling back to the root), with `status`.
async fn error_page(st: &AppState, a: &Admin, root: Root, rel: &str, e: FsError) -> Response {
    let status = e.status();
    let msg = Some((e.msg().to_string(), true));
    let mut r = match page(st, a, root, rel, msg.clone()).await {
        Ok(r) => r,
        Err(_) => match page(st, a, root, "", msg).await {
            Ok(r) => r,
            Err(_) => e.msg().to_string().into_response(),
        },
    };
    *r.status_mut() = status;
    r
}

pub(crate) async fn index(
    State(st): State<AppState>,
    a: Admin,
    Query(q): Query<FilesQ>,
) -> PageResult {
    let root = Root::parse(&q.root).unwrap_or(Root::Uploads);
    let (msg, err) = q.flash.verify(&st);
    match page(&st, &a, root, &q.path, msg.map(|m| (m, err))).await {
        Ok(r) => Ok(r),
        Err(e) => Ok(error_page(&st, &a, root, "", e).await),
    }
}

// ---------- actions ----------

struct Fields(Vec<(String, String)>);

impl Fields {
    fn get(&self, k: &str) -> &str {
        self.0
            .iter()
            .find(|(n, _)| n == k)
            .map(|(_, v)| v.as_str())
            .unwrap_or("")
    }
    fn all(&self, k: &str) -> Vec<&str> {
        self.0
            .iter()
            .filter(|(n, _)| n == k)
            .map(|(_, v)| v.as_str())
            .collect()
    }
}

/// Outcome of an action: message and whether a library scan should follow.
type Done = (String, bool);

fn need_writable(cfg: &Config, root: Root) -> Result<(), FsError> {
    if root.writable(cfg) {
        Ok(())
    } else {
        Err(FsError::ReadOnly(format!(
            "{} is read-only (mount /music without :ro to manage it)",
            root.label()
        )))
    }
}

/// An item name inside the current folder (one segment).
fn item_rel(dir: &str, item: &str) -> Result<String, FsError> {
    if split_rel(item)?.len() != 1 {
        return Err(bad("invalid item name"));
    }
    Ok(if dir.is_empty() {
        item.to_string()
    } else {
        format!("{dir}/{item}")
    })
}

/// "uploads/A/B" -> (Uploads, "A/B")
fn parse_dest(s: &str) -> Result<(Root, &str), FsError> {
    let (r, rel) = s.split_once('/').unwrap_or((s, ""));
    let root = Root::parse(r).ok_or_else(|| bad("choose a destination folder"))?;
    Ok((root, rel))
}

fn plural(n: usize, what: &str) -> String {
    if n == 1 {
        format!("1 {what}")
    } else {
        format!("{n} {what}s")
    }
}

async fn mkdir(st: &AppState, root: Root, path: &str, name: &str) -> Result<Done, FsError> {
    let cfg = st.config.clone();
    need_writable(&cfg, root)?;
    let name = check_name(name).map_err(bad)?;
    let (p, n) = (path.to_string(), name.clone());
    blocking(move || {
        let dir = resolve_dir(&cfg, root, &p)?;
        let c = child(&dir, &n)?;
        fs::create_dir(&c.entry)?;
        Ok(())
    })
    .await?;
    Ok((format!("Folder “{name}” created."), false))
}

async fn rename(
    st: &AppState,
    root: Root,
    path: &str,
    item: &str,
    name: &str,
) -> Result<Done, FsError> {
    let cfg = st.config.clone();
    need_writable(&cfg, root)?;
    let name = check_name(name).map_err(bad)?;
    let rel = item_rel(path, item)?;
    let (p, n) = (path.to_string(), name.clone());
    let (from, to) = blocking(move || {
        let from = resolve(&cfg, root, &rel)?;
        let dir = resolve_dir(&cfg, root, &p)?;
        let to = child(&dir, &n)?;
        rename_noreplace(&from.entry, &to.entry)?;
        Ok((from, to))
    })
    .await?;
    after_move(st, &from, &to)
        .await
        .map_err(|e| FsError::Io(e.to_string()))?;
    Ok((format!("Renamed to “{name}”."), root.scanned()))
}

/// Unique trash folder for this delete: trash/<time>-<root>.
fn trash_batch(cfg: &Config, root: Root) -> Result<Entry, FsError> {
    let t = now();
    let stamp = format!(
        "{}-{:02}-{}",
        fmt_time(Some(t))
            .trim_end_matches(" UTC")
            .replace(' ', "_")
            .replace(':', "-"),
        t % 60,
        root.id()
    );
    let trash = resolve_dir(cfg, Root::Trash, "")?;
    for i in 0..1000 {
        let name = if i == 0 {
            stamp.clone()
        } else {
            format!("{stamp}-{i}")
        };
        if let Ok(c) = child(&trash, &name) {
            return Ok(c);
        }
    }
    Err(FsError::Conflict("trash folder name taken".into()))
}

async fn transfer(
    st: &AppState,
    op: &str,
    root: Root,
    path: &str,
    items: &[&str],
    dest: &str,
) -> Result<Done, FsError> {
    if items.is_empty() {
        return Err(bad("select at least one file or folder"));
    }
    let rels = items
        .iter()
        .map(|i| item_rel(path, i))
        .collect::<Result<Vec<_>, _>>()?;
    transfer_rels(st, op, root, rels, dest).await
}

/// Moves the library files at `paths` (absolute, inside uploads or MUSIC_DIR) to the trash,
/// one trash batch per root; their tracks leave the library. Refuses the lot when one path is
/// outside the scanned roots or on a read-only root. Returns how many files were moved.
pub(crate) async fn trash_library_files(st: &AppState, paths: &[String]) -> Result<usize, FsError> {
    let mut by_root: Vec<(Root, Vec<String>)> = Vec::new();
    for p in paths {
        let (root, rel) = library_rel(&st.config, p)
            .ok_or_else(|| bad("a file is outside the library folders"))?;
        need_writable(&st.config, root)?;
        match by_root.iter_mut().find(|(r, _)| *r == root) {
            Some((_, v)) => v.push(rel),
            None => by_root.push((root, vec![rel])),
        }
    }
    let mut n = 0;
    for (root, rels) in by_root {
        n += rels.len();
        transfer_rels(st, "delete", root, rels, "").await?;
    }
    Ok(n)
}

/// Absolute library path -> (root, relative path), for files under uploads or MUSIC_DIR.
pub(crate) fn library_rel(cfg: &Config, path: &str) -> Option<(Root, String)> {
    let p = Path::new(path);
    [Root::Uploads, Root::Music].into_iter().find_map(|root| {
        let rel = p.strip_prefix(root.path(cfg)).ok()?.to_str()?;
        (!rel.is_empty() && split_rel(rel).is_ok()).then(|| (root, rel.to_string()))
    })
}

async fn transfer_rels(
    st: &AppState,
    op: &str,
    root: Root,
    rels: Vec<String>,
    dest: &str,
) -> Result<Done, FsError> {
    let cfg = st.config.clone();
    let permanent = op == "delete" && root == Root::Trash;
    if op != "copy" {
        need_writable(&cfg, root)?;
    }
    let dest = if op == "delete" {
        None
    } else {
        let (dr, drel) = parse_dest(dest)?;
        need_writable(&cfg, dr)?;
        Some((dr, drel.to_string()))
    };
    // Resolve and check everything before touching anything.
    let op2 = op.to_string();
    let plan = blocking(move || {
        let srcs = rels
            .iter()
            .map(|r| resolve(&cfg, root, r))
            .collect::<Result<Vec<_>, _>>()?;
        let mut pairs = Vec::new();
        if permanent {
            return Ok(srcs.into_iter().map(|s| (s, None)).collect::<Vec<_>>());
        }
        if op2 == "delete" {
            let batch = trash_batch(&cfg, root)?;
            for s in srcs {
                let mut t = batch.clone();
                for seg in s.rel.split('/') {
                    t.rel = format!("{}/{seg}", t.rel);
                    t.logical = t.logical.join(seg);
                    t.entry = t.entry.join(seg);
                }
                t.target = t.entry.clone();
                pairs.push((s, Some(t)));
            }
            return Ok(pairs);
        }
        let (dr, drel) = dest.expect("dest");
        let ddir = resolve_dir(&cfg, dr, &drel)?;
        for s in srcs {
            let name = s
                .entry
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or_default()
                .to_string();
            if !s.is_link() && s.is_dir() && ddir.target.starts_with(&s.target) {
                return Err(bad("a folder can't be moved or copied into itself"));
            }
            if op2 == "copy" {
                check_tree(&s.entry, 0)?;
            }
            let t = child(&ddir, &name)?;
            pairs.push((s, Some(t)));
        }
        Ok(pairs)
    })
    .await?;

    let mut rescan = false;
    let mut done = 0;
    for (src, to) in &plan {
        let (s2, t2, op2) = (src.clone(), to.clone(), op.to_string());
        let res = blocking(move || {
            match (op2.as_str(), &t2) {
                (_, None) => remove_tree(&s2.entry)?,
                ("copy", Some(t)) => copy_tree(&s2.entry, &t.entry)?,
                (_, Some(t)) => {
                    if let Some(parent) = t.entry.parent() {
                        fs::create_dir_all(parent)?;
                    }
                    move_path(&s2.entry, &t.entry)?
                }
            }
            Ok(())
        })
        .await;
        if let Err(e) = res {
            let msg = format!("{} (after {} of {} items)", e.msg(), done, plan.len());
            return Err(match e {
                FsError::Conflict(_) => FsError::Conflict(msg),
                FsError::Bad(_) => FsError::Bad(msg),
                _ => FsError::Io(msg),
            });
        }
        if op != "copy" {
            if let Some(t) = to {
                after_move(st, src, t)
                    .await
                    .map_err(|e| FsError::Io(e.to_string()))?;
            }
        }
        rescan |= src.root.scanned() || to.as_ref().is_some_and(|t| t.root.scanned());
        done += 1;
    }
    let n = plural(done, "item");
    let msg = match op {
        "copy" => format!("Copied {n}."),
        "move" => format!("Moved {n}."),
        _ if permanent => format!("Deleted {n} permanently."),
        _ => format!("Moved {n} to the trash."),
    };
    Ok((msg, rescan))
}

/// `POST /admin/files`: op = mkdir | rename | move | copy | delete (form fields: root, path,
/// name, item (repeated), dest).
pub(crate) async fn action(
    State(st): State<AppState>,
    a: Admin,
    RawForm(body): RawForm,
) -> Response {
    let f = Fields(form_urlencoded::parse(&body).into_owned().collect());
    let Some(root) = Root::parse(f.get("root")) else {
        return (StatusCode::BAD_REQUEST, "unknown folder").into_response();
    };
    let path = f.get("path");
    let res = match f.get("op") {
        "mkdir" => mkdir(&st, root, path, f.get("name")).await,
        "rename" => rename(&st, root, path, f.get("item"), f.get("name")).await,
        op @ ("move" | "copy" | "delete") => {
            transfer(&st, op, root, path, &f.all("item"), f.get("dest")).await
        }
        _ => Err(bad("unknown action")),
    };
    match res {
        Ok((msg, rescan)) => {
            tracing::info!(
                "files: {} {} in {}/{} by {}",
                f.get("op"),
                f.all("item").join(", "),
                root.id(),
                path,
                a.0.username
            );
            if rescan {
                scanner::trigger_scan(&st).await;
            }
            super::flash(&st, &files_href(root, path), &msg)
        }
        Err(e) => {
            tracing::warn!("files: {} refused: {}", f.get("op"), e.msg());
            // Back to the same folder (or the root when that folder is gone or invalid) with
            // the error as a flash, so the address bar keeps the current root and path.
            let p = {
                let (c, r) = (st.config.clone(), path.to_string());
                match blocking(move || resolve_dir(&c, root, &r)).await {
                    Ok(_) => path,
                    Err(_) => "",
                }
            };
            super::flash(&st, &files_href(root, p), &format!("!{}", e.msg()))
        }
    }
}
