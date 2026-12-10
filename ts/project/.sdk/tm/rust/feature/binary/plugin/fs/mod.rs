// The binary feature's fs plugin: path sources, save and saveInto, atomic
// writes. The only code in the SDK that opens a file: a string anywhere else
// is content.

use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Read, Seek, SeekFrom};
use std::path::{Component, Path, PathBuf};
use std::rc::Rc;

use ring::digest::{Context as Hash, SHA256};

use crate::core::context::Context;
use crate::core::control::ResumeToken;
use crate::core::error::ProjectNameError;
use crate::feature::binary::{ChunkSink, FsPlugin, FILE_TRUNCATE, FILE_WRITE};
use crate::utility::binary::{io_error, io_name, BinarySource, SourceContent};
use crate::utility::clean::base64_encode;

type Res<T> = Result<T, ProjectNameError>;

fn err(code: &str, msg: &str) -> ProjectNameError {
    ProjectNameError::new(code, msg)
}

fn changed() -> ProjectNameError {
    err("binary_source_refused", "The file given to binary.path() changed size since it was named.")
}

fn exists() -> ProjectNameError {
    err("binary_exists", "The destination exists; pass overwrite: true to replace it.")
}

// A file system failure as the SDK's own error, named by its errno alone:
// a platform message holds the path. The cause is kept, unserialised.
fn failed(code: &str, what: &str, e: std::io::Error) -> ProjectNameError {
    let mut out = err(code, &format!("{} ({}).", what, io_name(&e)));
    out.cause = Some(Rc::new(e));
    out
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
const NONBLOCK: i32 = 0x4;
#[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64", target_arch = "x86",
    target_arch = "arm", target_arch = "riscv64")))]
const NONBLOCK: i32 = 0o4000;
// Elsewhere the check of the path just before the open is all there is: a
// FIFO put there between the two can still block the open.
#[cfg(not(any(target_os = "macos", target_os = "ios", all(target_os = "linux", any(target_arch = "x86_64",
    target_arch = "aarch64", target_arch = "x86", target_arch = "arm", target_arch = "riscv64")))))]
const NONBLOCK: i32 = 0;

// The file a path named, as its device and inode; none where the platform
// has no inode, and then only the size holds it.
fn file_id(meta: &fs::Metadata) -> Option<(u64, u64)> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        Some((meta.dev(), meta.ino()))
    }
    #[cfg(not(unix))]
    {
        let _ = meta;
        None
    }
}

// A local file the caller named in their own code, sized and identified
// when named.
struct PathContent {
    path: PathBuf,
    size: u64,
    id: Option<(u64, u64)>,
}

impl SourceContent for PathContent {
    fn kind(&self) -> &'static str {
        "path"
    }

    fn size(&self) -> Option<u64> {
        Some(self.size)
    }

    fn replayable(&self) -> bool {
        true
    }

    fn open(&self, ctx: &Context) -> Res<Box<dyn Read>> {
        self.open_at(ctx, 0)
    }

    // Opened without blocking, and the open file is what is checked; read
    // from `offset` by a seek.
    fn open_at(&self, _ctx: &Context, offset: u64) -> Res<Box<dyn Read>> {
        let gone = || err("binary_source_refused", "The path given to binary.path() is no longer the file it named.");
        if !fs::metadata(&self.path).map(|m| m.is_file()).unwrap_or(true) {
            return Err(gone());
        }
        let mut options = OpenOptions::new();
        options.read(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.custom_flags(NONBLOCK);
        }
        let file = options
            .open(&self.path)
            .map_err(|e| failed("binary_source_refused", "The file given to binary.path() cannot be opened", e))?;
        let meta = file
            .metadata()
            .map_err(|e| failed("binary_source_refused", "The file given to binary.path() cannot be read", e))?;
        if !meta.is_file() || (self.id.is_some() && file_id(&meta) != self.id) {
            return Err(gone());
        }
        if meta.len() != self.size {
            return Err(changed());
        }
        let mut file = file;
        let offset = offset.min(self.size);
        file.seek(SeekFrom::Start(offset))
            .map_err(|e| failed("binary_source_refused", "The file given to binary.path() cannot be read", e))?;
        Ok(Box::new(Exact { file, left: self.size - offset }))
    }
}

// Exactly the stat'd size, or the source changed under the transfer.
struct Exact {
    file: File,
    left: u64,
}

impl Read for Exact {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if 0 == self.left || buf.is_empty() {
            return Ok(0);
        }
        let want = buf.len().min(self.left.min(65536) as usize);
        let n = self.file.read(&mut buf[..want]).map_err(|e| {
            io_error(failed("binary_source_refused", "The file given to binary.path() cannot be read", e))
        })?;
        if 0 == n {
            return Err(io_error(changed()));
        }
        self.left -= n as u64;
        Ok(n)
    }
}

// The base inside a partial's name is cut so the whole fits a file system's
// name limit, at a character boundary.
const PART_BASE_MAX: usize = 232;

// The start of every partial of a destination.
fn part_prefix(file: &Path) -> String {
    let base = file.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    let mut end = base.len().min(PART_BASE_MAX);
    while !base.is_char_boundary(end) {
        end -= 1;
    }
    format!(".{}.", &base[..end])
}

fn part_name(file: &Path) -> PathBuf {
    let mut bytes = [0u8; 8];
    getrandom::getrandom(&mut bytes).expect("no source of random bytes for a partial file name");
    let hex: String = bytes.iter().map(|b| format!("{:02x}", b)).collect();
    file.with_file_name(format!("{}{}.part", part_prefix(file), hex))
}

// What follows the prefix in a partial's name: its random tag and `.part`.
fn part_tail(tail: &str) -> bool {
    21 == tail.len()
        && tail.ends_with(".part")
        && tail[..16].bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

// Owner-only, created afresh: never through a link a race put there.
fn create_part(part: &Path) -> std::io::Result<File> {
    let mut options = OpenOptions::new();
    options.read(true).write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(part)
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
const NOFOLLOW: i32 = 0x100;
#[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "x86", target_arch = "riscv64")))]
const NOFOLLOW: i32 = 0o400000;
#[cfg(all(target_os = "linux", any(target_arch = "aarch64", target_arch = "arm")))]
const NOFOLLOW: i32 = 0o100000;
// Elsewhere the name is held to the opened file instead, below.
#[cfg(not(any(target_os = "macos", target_os = "ios", all(target_os = "linux", any(target_arch = "x86_64",
    target_arch = "x86", target_arch = "riscv64", target_arch = "aarch64", target_arch = "arm")))))]
const NOFOLLOW: i32 = 0;

// One name, and the process's own user where the platform says who that is.
fn alone(meta: &fs::Metadata) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        // std names no process user; /proc does where there is one.
        let user = fs::metadata("/proc/self").map(|m| m.uid()).ok();
        meta.is_file() && 1 == meta.nlink() && user.map_or(true, |u| u == meta.uid())
    }
    // Stable std reports no link count on Windows: the content hash alone
    // binds the partial there.
    #[cfg(not(unix))]
    {
        meta.is_file()
    }
}

// A platform with no inode holds a name to its file by the checks above alone.
fn same_file(a: &fs::Metadata, id: Option<(u64, u64)>) -> bool {
    match (file_id(a), id) {
        (Some(x), Some(y)) => x == y,
        _ => true,
    }
}

fn ours(path: &Path, id: Option<(u64, u64)>) -> bool {
    fs::symlink_metadata(path).map_or(false, |m| m.is_file() && same_file(&m, id))
}

fn sha256_of(hash: &Hash) -> String {
    base64_encode(hash.clone().finish().as_ref())
}

const CHUNK: usize = 65536;

fn write_some(file: &mut File, buf: &[u8]) -> std::io::Result<usize> {
    let call = FILE_WRITE.with(|c| c.borrow().clone());
    call(file, buf)
}

fn set_len(file: &File, len: u64) -> std::io::Result<()> {
    let call = FILE_TRUNCATE.with(|c| c.borrow().clone());
    call(&|len| file.set_len(len), len)
}

// The partial a resume token names, opened before any request and checked
// on the open file: this destination's own, never through a link, a regular
// file with one name, holding exactly the bytes the token binds.
fn resume_part(file: &Path, token: &ResumeToken) -> Res<(PathBuf, File, Option<(u64, u64)>, u64, Hash)> {
    let refused = |why: &str| err("binary_resume_invalid", &format!("The resume token does not fit this download: {}.", why));
    let prefix = part_prefix(file);
    let name = token.part.as_str();
    if !name.starts_with(&prefix) || !part_tail(&name[prefix.len()..]) {
        return Err(refused("it names no partial file of this destination"));
    }
    let part = file.with_file_name(name);
    let mut options = OpenOptions::new();
    options.read(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(NOFOLLOW);
    }
    let mut handle = options
        .open(&part)
        .map_err(|e| refused(&format!("its partial file cannot be opened ({})", io_name(&e))))?;
    let meta = handle.metadata().map_err(|e| refused(&format!("its partial file cannot be opened ({})", io_name(&e))))?;
    let id = file_id(&meta);
    let named = fs::symlink_metadata(&part).ok();
    if !alone(&meta) || !named.map_or(false, |n| !n.file_type().is_symlink() && same_file(&n, id)) {
        return Err(refused("its partial file is not a file of this download alone"));
    }
    if meta.len() != token.offset {
        return Err(refused(&format!("its partial file holds {} bytes, not {}", meta.len(), token.offset)));
    }
    let mut hash = Hash::new(&SHA256);
    let mut buf = vec![0u8; CHUNK];
    loop {
        let n = handle.read(&mut buf).map_err(|_| refused("its partial file does not hold the bytes it was kept with"))?;
        if 0 == n {
            break;
        }
        hash.update(&buf[..n]);
    }
    if sha256_of(&hash) != token.sha256 {
        return Err(refused("its partial file does not hold the bytes it was kept with"));
    }
    Ok((part, handle, id, meta.len(), hash))
}

// A temporary file beside the destination, or a kept partial already
// opened: moved into place whole, removed, or kept for a later resume. A
// running SHA-256 of what it holds binds a token.
struct PartSink {
    file: Option<File>,
    part: PathBuf,
    target: PathBuf,
    overwrite: bool,
    settled: bool,
    resumed: bool,
    id: Option<(u64, u64)>,
    position: u64,
    hash: Hash,
}

// A caller's callback that panics unwinds through here: a fresh partial goes
// with it, and a resumed one is left as the token found it.
impl Drop for PartSink {
    fn drop(&mut self) {
        if !self.settled {
            self.file = None;
            if !self.resumed && ours(&self.part, self.id) {
                let _ = fs::remove_file(&self.part);
            }
        }
    }
}

impl PartSink {
    fn replaced(&self) -> ProjectNameError {
        err(
            if self.resumed { "binary_resume_invalid" } else { "binary_path_refused" },
            "The partial file was replaced while it was written.",
        )
    }

    // Only the file this sink wrote is ever moved into place.
    fn place(&self) -> Res<()> {
        if !ours(&self.part, self.id) {
            return Err(self.replaced());
        }
        self.mv()?;
        if !ours(&self.target, self.id) {
            let _ = fs::remove_file(&self.target);
            return Err(self.replaced());
        }
        Ok(())
    }

    fn mv(&self) -> Res<()> {
        let io = |e: std::io::Error| failed("binary_path_refused", "The download cannot be moved into place", e);
        if self.overwrite {
            if let Ok(meta) = fs::symlink_metadata(&self.target) {
                if meta.file_type().is_symlink() || !meta.is_file() {
                    return Err(err("binary_path_refused", "The destination became a link or a directory."));
                }
            }
            return fs::rename(&self.part, &self.target).map_err(io);
        }
        match fs::hard_link(&self.part, &self.target) {
            Ok(()) => fs::remove_file(&self.part).map_err(io),
            Err(e) if ErrorKind::AlreadyExists == e.kind() => Err(exists()),
            // Where a hard link cannot be made: check, then rename.
            Err(_) => {
                if fs::symlink_metadata(&self.target).is_ok() {
                    return Err(exists());
                }
                fs::rename(&self.part, &self.target).map_err(io)
            }
        }
    }

    fn writing(e: std::io::Error) -> ProjectNameError {
        failed("binary_path_refused", "The download cannot be written", e)
    }
}

impl ChunkSink for PartSink {
    fn write(&mut self, chunk: &[u8]) -> Res<()> {
        let Some(file) = self.file.as_mut() else {
            return Ok(());
        };
        file.seek(SeekFrom::Start(self.position)).map_err(PartSink::writing)?;
        let start = self.position;
        let mut at = 0;
        while at < chunk.len() {
            let wrote = match write_some(file, &chunk[at..]) {
                Ok(0) => Err(ErrorKind::WriteZero.into()),
                Err(e) if ErrorKind::Interrupted == e.kind() => continue,
                wrote => wrote,
            };
            match wrote {
                Ok(n) => {
                    at += n;
                    self.position += n as u64;
                }
                Err(e) => {
                    // A chunk is kept whole or not at all; a partial that
                    // cannot be cut back keeps the position of what it holds.
                    if start < self.position && set_len(file, start).is_ok() {
                        self.position = start;
                    }
                    return Err(PartSink::writing(e));
                }
            }
        }
        self.hash.update(chunk);
        Ok(())
    }

    fn commit(&mut self) -> Res<()> {
        if let Some(file) = self.file.take() {
            file.sync_all().map_err(PartSink::writing)?;
        }
        self.settled = true;
        let placed = self.place();
        if placed.is_err() && ours(&self.part, self.id) {
            let _ = fs::remove_file(&self.part);
        }
        placed
    }

    fn abort(&mut self) {
        self.settled = true;
        self.file = None;
        if ours(&self.part, self.id) {
            let _ = fs::remove_file(&self.part);
        }
    }

    fn keeps(&self) -> bool {
        true
    }

    fn part(&self) -> String {
        self.part.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default()
    }

    fn size(&self) -> u64 {
        self.position
    }

    fn truncate(&mut self) -> Res<()> {
        if let Some(file) = self.file.as_mut() {
            set_len(file, 0).map_err(PartSink::writing)?;
        }
        self.position = 0;
        self.hash = Hash::new(&SHA256);
        Ok(())
    }

    fn read(&mut self, each: &mut dyn FnMut(&[u8])) -> Res<()> {
        let Some(file) = self.file.as_mut() else {
            return Ok(());
        };
        file.seek(SeekFrom::Start(0)).map_err(PartSink::writing)?;
        let mut left = self.position;
        let mut buf = vec![0u8; CHUNK];
        while 0 < left {
            let want = buf.len().min(left as usize);
            let n = file.read(&mut buf[..want]).map_err(PartSink::writing)?;
            if 0 == n {
                break;
            }
            each(&buf[..n]);
            left -= n as u64;
        }
        Ok(())
    }

    fn keep(&mut self) {
        if let Some(file) = self.file.take() {
            let _ = file.sync_all();
        }
        self.settled = true;
    }

    fn sha256(&self) -> String {
        sha256_of(&self.hash)
    }
}

struct Plugin;

impl FsPlugin for Plugin {
    fn source(&self, path: &str, name: Option<&str>, ty: Option<&str>) -> Res<BinarySource> {
        if path.is_empty() {
            return Err(err("binary_source_refused", "binary.path() takes the path of a file."));
        }
        let meta = fs::metadata(path)
            .map_err(|_| err("binary_source_refused", "The file given to binary.path() cannot be read."))?;
        if !meta.is_file() {
            return Err(err("binary_source_refused", "The path given to binary.path() is not a file."));
        }
        let base = Path::new(path).file_name().map(|n| n.to_string_lossy().to_string());
        let content = PathContent { path: PathBuf::from(path), size: meta.len(), id: file_id(&meta) };
        Ok(BinarySource::from_content(Rc::new(content), name.or(base.as_deref()), ty))
    }

    // A link, a directory or a special file there is refused, and an
    // existing file is kept unless overwrite.
    fn target(&self, path: &str, overwrite: bool) -> Res<String> {
        if path.is_empty() {
            return Err(err("binary_path_refused", "save() takes the path of the file to write."));
        }
        let file = std::path::absolute(path)
            .map_err(|_| err("binary_path_refused", "The destination cannot be inspected."))?;
        let parent = file.parent().unwrap_or(Path::new("/"));
        let dir = fs::metadata(parent)
            .map_err(|e| failed("binary_path_refused", "The destination's directory cannot be used", e))?;
        if !dir.is_dir() {
            return Err(err("binary_path_refused", "The destination's directory is not a directory."));
        }
        match fs::symlink_metadata(&file) {
            Err(e) if ErrorKind::NotFound == e.kind() => {}
            Err(e) => {
                return Err(err("binary_path_refused", &format!("The destination cannot be inspected ({}).", io_name(&e))))
            }
            Ok(meta) => {
                let ft = meta.file_type();
                if ft.is_symlink() || !ft.is_file() {
                    let what = if ft.is_symlink() { "link" } else if ft.is_dir() { "directory" } else { "special file" };
                    return Err(err(
                        "binary_path_refused",
                        &format!("The destination is a {}, which a download never writes through.", what),
                    ));
                }
                if !overwrite {
                    return Err(exists());
                }
            }
        }
        Ok(file.to_string_lossy().to_string())
    }

    fn directory(&self, dir: &str) -> Res<String> {
        let refused = || err("binary_path_refused", "saveInto() takes an existing directory.");
        let real = fs::canonicalize(dir).map_err(|_| refused())?;
        if !real.is_dir() {
            return Err(refused());
        }
        Ok(real.to_string_lossy().to_string())
    }

    // A name joined to the directory, which the result must stay inside.
    fn inside(&self, dir: &str, name: &str) -> Res<String> {
        let rel = Path::new(name);
        let mut parts = rel.components();
        let single = matches!((parts.next(), parts.next()), (Some(Component::Normal(_)), None));
        if !single {
            return Err(err("binary_path_refused", "The file name does not stay inside the directory."));
        }
        Ok(Path::new(dir).join(rel).to_string_lossy().to_string())
    }

    fn sink(&self, file: &str, overwrite: bool) -> Res<Box<dyn ChunkSink>> {
        let target = PathBuf::from(file);
        let part = part_name(&target);
        let cannot = |e| failed("binary_path_refused", "The partial file cannot be created", e);
        let handle = create_part(&part).map_err(cannot)?;
        let id = match handle.metadata() {
            Ok(meta) => file_id(&meta),
            Err(e) => {
                drop(handle);
                let _ = fs::remove_file(&part);
                return Err(cannot(e));
            }
        };
        Ok(Box::new(PartSink {
            file: Some(handle),
            part,
            target,
            overwrite,
            settled: false,
            resumed: false,
            id,
            position: 0,
            hash: Hash::new(&SHA256),
        }))
    }

    fn resume(&self, file: &str, overwrite: bool, token: &ResumeToken) -> Res<Box<dyn ChunkSink>> {
        let target = PathBuf::from(file);
        let (part, handle, id, size, hash) = resume_part(&target, token)?;
        Ok(Box::new(PartSink {
            file: Some(handle),
            part,
            target,
            overwrite,
            settled: false,
            resumed: true,
            id,
            position: size,
            hash,
        }))
    }
}

pub fn plugin() -> Rc<dyn FsPlugin> {
    Rc::new(Plugin)
}
