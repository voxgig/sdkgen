// The binary feature's stream plugin: content read as it is sent, once, from
// a caller's reader. It is never buffered to be sent again.

use std::cell::{Cell, RefCell};
use std::io::Read;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::feature::binary::StreamPlugin;
use crate::utility::binary::{io_error, BinarySource, SourceContent};

struct StreamContent {
    reader: RefCell<Option<Box<dyn Read>>>,
    size: Option<u64>,
    spent: Cell<bool>,
}

impl SourceContent for StreamContent {
    fn kind(&self) -> &'static str {
        "stream"
    }

    fn size(&self) -> Option<u64> {
        self.size
    }

    fn replayable(&self) -> bool {
        false
    }

    fn spent(&self) -> bool {
        self.spent.get()
    }

    fn release(&self) {
        self.reader.borrow_mut().take();
        self.spent.set(true);
    }

    fn open(&self, _ctx: &Context) -> Result<Box<dyn Read>, ProjectNameError> {
        let reader = self.reader.borrow_mut().take();
        self.spent.set(true);
        match reader {
            Some(inner) => Ok(Box::new(Declared { inner, size: self.size, count: 0 })),
            None => Err(ProjectNameError::new(
                "binary_source_spent",
                "A stream source is read once, and this one has been: build a new one to send it again.",
            )),
        }
    }
}

// A reader held to the size its source declared.
struct Declared {
    inner: Box<dyn Read>,
    size: Option<u64>,
    count: u64,
}

impl Read for Declared {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if buf.is_empty() {
            return Ok(0);
        }
        let n = self.inner.read(buf)?;
        self.count += n as u64;
        if let Some(size) = self.size {
            if size < self.count {
                return Err(io_error(ProjectNameError::new(
                    "binary_source_refused",
                    &format!("A stream source gave more than the {} bytes it declared.", size),
                )));
            }
            if 0 == n && self.count != size {
                return Err(io_error(ProjectNameError::new(
                    "binary_source_refused",
                    &format!("A stream source gave {} of the {} bytes it declared.", self.count, size),
                )));
            }
        }
        Ok(n)
    }
}

struct Plugin;

impl StreamPlugin for Plugin {
    fn source(
        &self,
        reader: Box<dyn Read>,
        size: Option<u64>,
        name: Option<&str>,
        ty: Option<&str>,
    ) -> Result<BinarySource, ProjectNameError> {
        let content = StreamContent { reader: RefCell::new(Some(reader)), size, spent: Cell::new(false) };
        Ok(BinarySource::from_content(Rc::new(content), name, ty))
    }
}

pub fn plugin() -> Rc<dyn StreamPlugin> {
    Rc::new(Plugin)
}
