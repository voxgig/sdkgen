// The binary feature's digest plugin: SHA-256 and SHA-512, fed chunk by
// chunk and read once as base64. MD5 is not one.

use std::rc::Rc;

use ring::digest::{Context as Hash, SHA256, SHA512};

use crate::feature::binary::{DigestPlugin, Hasher};
use crate::utility::clean::base64_encode;

struct Sha(Option<Hash>);

impl Hasher for Sha {
    fn update(&mut self, chunk: &[u8]) {
        if let Some(h) = self.0.as_mut() {
            h.update(chunk);
        }
    }

    fn digest(&mut self) -> String {
        self.0.take().map(|h| base64_encode(h.finish().as_ref())).unwrap_or_default()
    }
}

struct Plugin;

impl DigestPlugin for Plugin {
    fn hasher(&self, algorithm: &str) -> Box<dyn Hasher> {
        Box::new(Sha(Some(Hash::new(if "sha-512" == algorithm { &SHA512 } else { &SHA256 }))))
    }
}

pub fn plugin() -> Rc<dyn DigestPlugin> {
    Rc::new(Plugin)
}
