// The binary feature's fs plugin: path sources, save and saveInto, atomic
// writes. The only code in the SDK that opens a file: a string anywhere else
// is content.

use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Read, Write};
use std::path::{Component, Path, PathBuf};
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::feature::binary::{ChunkSink, FsPlugin};
use crate::utility::binary::{io_error, BinarySource, SourceContent};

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

// A local file the caller named in their own code, sized when named.
struct PathContent {
    path: PathBuf,
    size: u64,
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

    fn open(&self, _ctx: &Context) -> Res<Box<dyn Read>> {
        let file = File::open(&self.path)
            .map_err(|_| err("binary_source_refused", "The file given to binary.path() cannot be read."))?;
        let size = file.metadata().map(|m| m.len()).map_err(|_| changed())?;
        if size != self.size {
            return Err(changed());
        }
        Ok(Box::new(Exact { file, left: self.size }))
    }
}

// Exactly the stat'd size, or the source changed under the transfer.
struct Exact {
    file: File,
    left: u64,
}

impl Read for Exact {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if 0 == self.left {
            return Ok(0);
        }
        let want = buf.len().min(self.left.min(65536) as usize);
        let n = self.file.read(&mut buf[..want])?;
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

fn part_name(file: &Path) -> PathBuf {
    let mut bytes = [0u8; 8];
    getrandom::getrandom(&mut bytes).expect("no source of random bytes for a partial file name");
    let hex: String = bytes.iter().map(|b| format!("{:02x}", b)).collect();
    let base = file.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    let mut end = base.len().min(PART_BASE_MAX);
    while !base.is_char_boundary(end) {
        end -= 1;
    }
    file.with_file_name(format!(".{}.{}.part", &base[..end], hex))
}

// Owner-only, created afresh: never through a link a race put there.
fn create_part(part: &Path) -> std::io::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(part)
}

// A temporary file beside the destination, moved into place whole or removed.
struct PartSink {
    file: Option<File>,
    part: PathBuf,
    target: PathBuf,
    overwrite: bool,
    settled: bool,
}

// A caller's callback that panics unwinds through here: the partial goes
// with it.
impl Drop for PartSink {
    fn drop(&mut self) {
        if !self.settled {
            self.file = None;
            let _ = fs::remove_file(&self.part);
        }
    }
}

impl PartSink {
    fn place(&self) -> Res<()> {
        let io = |e: std::io::Error| err("binary_path_refused", &format!("The file could not be placed ({:?}).", e.kind()));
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
}

impl ChunkSink for PartSink {
    fn write(&mut self, chunk: &[u8]) -> Res<()> {
        match self.file.as_mut() {
            Some(file) => file
                .write_all(chunk)
                .map_err(|e| err("binary_path_refused", &format!("The file could not be written ({:?}).", e.kind()))),
            None => Ok(()),
        }
    }

    fn commit(&mut self) -> Res<()> {
        if let Some(file) = self.file.take() {
            file.sync_all()
                .map_err(|e| err("binary_path_refused", &format!("The file could not be written ({:?}).", e.kind())))?;
        }
        self.settled = true;
        let placed = self.place();
        if placed.is_err() {
            let _ = fs::remove_file(&self.part);
        }
        placed
    }

    fn abort(&mut self) {
        self.settled = true;
        self.file = None;
        let _ = fs::remove_file(&self.part);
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
        let content = PathContent { path: PathBuf::from(path), size: meta.len() };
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
        match fs::symlink_metadata(&file) {
            Err(e) if ErrorKind::NotFound == e.kind() => {}
            Err(e) => {
                return Err(err("binary_path_refused", &format!("The destination cannot be inspected ({:?}).", e.kind())))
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
        let handle = create_part(&part)
            .map_err(|e| err("binary_path_refused", &format!("The file could not be created ({:?}).", e.kind())))?;
        Ok(Box::new(PartSink { file: Some(handle), part, target, overwrite, settled: false }))
    }
}

pub fn plugin() -> Rc<dyn FsPlugin> {
    Rc::new(Plugin)
}
