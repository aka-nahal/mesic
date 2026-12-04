//! `.mcache` file format: a downloaded track encrypted with AES-256-GCM in 64 KiB chunks.
//!
//! ```text
//! header  : "MCACHE" | version u8 (=1) | 0u8 | file_id [16]          (24 bytes)
//! chunk i : nonce [12] (random) | ciphertext (≤ 64 KiB) | tag [16]
//! AAD     : file_id | i as u64 LE | last-chunk flag u8
//! ```
//! Every chunk but the last holds exactly 64 KiB of plaintext; the last one holds 0..64 KiB and
//! is sealed with the last flag, so truncating the file, swapping chunks between files or
//! reordering them fails authentication. Plaintext length follows from the file size, and any
//! byte range can be decrypted by reading only the chunks it touches (seeking).
use std::{
    fs::{File, OpenOptions},
    io::{self, Read, Seek, SeekFrom, Write},
    path::Path,
};

use aes_gcm::{
    aead::{rand_core::RngCore, Aead, KeyInit, OsRng, Payload},
    Aes256Gcm, Nonce,
};
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};

pub const CHUNK: usize = 64 * 1024;
const MAGIC: &[u8; 6] = b"MCACHE";
const VERSION: u8 = 1;
const NONCE: usize = 12;
const TAG: usize = 16;
pub const HEADER: u64 = 24;
const SEALED: u64 = (CHUNK + NONCE + TAG) as u64;

/// AES key derived from the server-issued per-device download key.
#[derive(Clone)]
pub struct Key {
    cipher: Aes256Gcm,
    /// Short id of the key, stored next to each download to detect key changes.
    pub fingerprint: String,
    /// HMAC key for the licence state in offline.db (see `Key::sign`).
    mac: [u8; 32],
}

impl Key {
    pub fn from_download_key(k: &str) -> Self {
        let aes = Sha256::new().chain_update(b"mesic-mcache-v1\0").chain_update(k.as_bytes()).finalize();
        let fp = Sha256::new().chain_update(b"mesic-key-id\0").chain_update(k.as_bytes()).finalize();
        let mac = Sha256::new().chain_update(b"mesic-license-mac-v1\0").chain_update(k.as_bytes()).finalize();
        Key {
            cipher: Aes256Gcm::new_from_slice(&aes).expect("32-byte key"),
            fingerprint: fp[..8].iter().map(|b| format!("{b:02x}")).collect(),
            mac: mac.into(),
        }
    }

    fn hmac(&self, data: &[u8]) -> Hmac<Sha256> {
        let mut m = <Hmac<Sha256> as Mac>::new_from_slice(&self.mac).expect("any key length");
        m.update(data);
        m
    }

    /// HMAC-SHA256 of `data` (hex), so local state can't be edited without the download key.
    pub fn sign(&self, data: &[u8]) -> String {
        self.hmac(data).finalize().into_bytes().iter().map(|b| format!("{b:02x}")).collect()
    }

    /// Constant-time check of a `sign` tag.
    pub fn verify(&self, data: &[u8], tag: &str) -> bool {
        let bytes: Option<Vec<u8>> =
            (0..tag.len()).step_by(2).map(|i| tag.get(i..i + 2).and_then(|h| u8::from_str_radix(h, 16).ok())).collect();
        bytes.is_some_and(|b| self.hmac(data).verify_slice(&b).is_ok())
    }
}

fn bad(msg: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, msg.to_string())
}

fn aad(file_id: &[u8; 16], index: u64, last: bool) -> [u8; 25] {
    let mut a = [0u8; 25];
    a[..16].copy_from_slice(file_id);
    a[16..24].copy_from_slice(&index.to_le_bytes());
    a[24] = last as u8;
    a
}

pub fn random_bytes<const N: usize>() -> [u8; N] {
    let mut b = [0u8; N];
    OsRng.fill_bytes(&mut b);
    b
}

/// Appends plaintext and writes sealed chunks as they fill; `finish` seals the tail.
pub struct Writer {
    file: File,
    key: Key,
    file_id: [u8; 16],
    index: u64,
    buf: Vec<u8>,
}

impl Writer {
    pub fn create(path: &Path, key: &Key) -> io::Result<Self> {
        let file_id = random_bytes::<16>();
        let mut file = File::create(path)?;
        file.write_all(MAGIC)?;
        file.write_all(&[VERSION, 0])?;
        file.write_all(&file_id)?;
        Ok(Writer { file, key: key.clone(), file_id, index: 0, buf: Vec::with_capacity(CHUNK) })
    }

    /// Reopens a partial file, dropping any half-written chunk. Returns the writer and how many
    /// plaintext bytes it already holds (where the download should resume).
    pub fn resume(path: &Path, key: &Key) -> io::Result<(Self, u64)> {
        let mut file = OpenOptions::new().read(true).write(true).open(path)?;
        let file_id = read_header(&mut file)?;
        let len = file.metadata()?.len();
        let index = (len - HEADER) / SEALED;
        file.set_len(HEADER + index * SEALED)?;
        file.seek(SeekFrom::End(0))?;
        let w = Writer { file, key: key.clone(), file_id, index, buf: Vec::with_capacity(CHUNK) };
        Ok((w, index * CHUNK as u64))
    }

    fn seal(&mut self, plain: &[u8], last: bool) -> io::Result<()> {
        let nonce = random_bytes::<NONCE>();
        let ct = self
            .key
            .cipher
            .encrypt(Nonce::from_slice(&nonce), Payload { msg: plain, aad: &aad(&self.file_id, self.index, last) })
            .map_err(|_| bad("encrypt failed"))?;
        self.file.write_all(&nonce)?;
        self.file.write_all(&ct)?;
        self.index += 1;
        Ok(())
    }

    pub fn write(&mut self, mut data: &[u8]) -> io::Result<()> {
        while !data.is_empty() {
            let n = (CHUNK - self.buf.len()).min(data.len());
            self.buf.extend_from_slice(&data[..n]);
            data = &data[n..];
            if self.buf.len() == CHUNK {
                let chunk = std::mem::take(&mut self.buf);
                self.seal(&chunk, false)?;
                self.buf = chunk;
                self.buf.clear();
            }
        }
        Ok(())
    }

    /// Seals the final chunk and syncs; returns the total plaintext length.
    pub fn finish(mut self) -> io::Result<u64> {
        let tail = std::mem::take(&mut self.buf);
        self.seal(&tail, true)?;
        self.file.sync_all()?;
        Ok((self.index - 1) * CHUNK as u64 + tail.len() as u64)
    }
}

fn read_header(file: &mut File) -> io::Result<[u8; 16]> {
    let mut h = [0u8; HEADER as usize];
    file.seek(SeekFrom::Start(0))?;
    file.read_exact(&mut h).map_err(|_| bad("not an mcache file"))?;
    if &h[..6] != MAGIC || h[6] != VERSION {
        return Err(bad("not an mcache file"));
    }
    Ok(h[8..24].try_into().unwrap())
}

/// Random-access decryption of a finished file.
pub struct Reader {
    file: File,
    key: Key,
    file_id: [u8; 16],
    chunks: u64,
    len: u64,
}

impl Reader {
    pub fn open(path: &Path, key: &Key) -> io::Result<Self> {
        let mut file = File::open(path)?;
        let file_id = read_header(&mut file)?;
        let body = file.metadata()?.len() - HEADER;
        let chunks = body.div_ceil(SEALED);
        let last = body.saturating_sub(chunks.saturating_sub(1) * SEALED);
        if chunks == 0 || last < (NONCE + TAG) as u64 {
            return Err(bad("truncated mcache file"));
        }
        let len = (chunks - 1) * CHUNK as u64 + last - (NONCE + TAG) as u64;
        Ok(Reader { file, key: key.clone(), file_id, chunks, len })
    }

    /// Plaintext length.
    pub fn len(&self) -> u64 {
        self.len
    }

    /// Decrypts chunk `i` (plaintext bytes `i*64K ..`).
    pub fn chunk(&mut self, i: u64) -> io::Result<Vec<u8>> {
        if i >= self.chunks {
            return Err(bad("chunk out of range"));
        }
        let last = i == self.chunks - 1;
        let size = if last { self.len - i * CHUNK as u64 + (NONCE + TAG) as u64 } else { SEALED };
        let mut b = vec![0u8; size as usize];
        self.file.seek(SeekFrom::Start(HEADER + i * SEALED))?;
        self.file.read_exact(&mut b)?;
        let (nonce, ct) = b.split_at(NONCE);
        self.key
            .cipher
            .decrypt(Nonce::from_slice(nonce), Payload { msg: ct, aad: &aad(&self.file_id, i, last) })
            .map_err(|_| bad("mcache chunk failed authentication"))
    }

    /// Plaintext bytes `start..end` (end exclusive, clamped to the length).
    #[cfg(test)]
    pub fn range(&mut self, start: u64, end: u64) -> io::Result<Vec<u8>> {
        let end = end.min(self.len);
        let mut out = Vec::with_capacity(end.saturating_sub(start) as usize);
        let mut pos = start;
        while pos < end {
            let i = pos / CHUNK as u64;
            let c = self.chunk(i)?;
            let from = (pos - i * CHUNK as u64) as usize;
            let to = ((end - i * CHUNK as u64) as usize).min(c.len());
            out.extend_from_slice(&c[from..to]);
            pos = i * CHUNK as u64 + to as u64;
        }
        Ok(out)
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use std::path::PathBuf;

    pub fn tmp(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("mesic-test-{}", hex(&random_bytes::<6>())));
        std::fs::create_dir_all(&d).unwrap();
        d.join(name)
    }
    fn hex(b: &[u8]) -> String {
        b.iter().map(|b| format!("{b:02x}")).collect()
    }
    pub fn sample(n: usize) -> Vec<u8> {
        (0..n).map(|i| (i * 31 % 251) as u8).collect()
    }
    pub fn encrypt(path: &Path, key: &Key, data: &[u8]) {
        let mut w = Writer::create(path, key).unwrap();
        for part in data.chunks(10_000) {
            w.write(part).unwrap();
        }
        assert_eq!(w.finish().unwrap(), data.len() as u64);
    }

    #[test]
    fn round_trip_various_sizes() {
        let key = Key::from_download_key("k1");
        for n in [0, 1, CHUNK - 1, CHUNK, CHUNK + 1, 3 * CHUNK + 777] {
            let p = tmp("a.mcache");
            let data = sample(n);
            encrypt(&p, &key, &data);
            let mut r = Reader::open(&p, &key).unwrap();
            assert_eq!(r.len(), n as u64);
            assert_eq!(r.range(0, u64::MAX).unwrap(), data, "size {n}");
        }
    }

    #[test]
    fn random_access_across_chunk_boundaries() {
        let key = Key::from_download_key("k1");
        let p = tmp("b.mcache");
        let data = sample(5 * CHUNK + 123);
        encrypt(&p, &key, &data);
        let mut r = Reader::open(&p, &key).unwrap();
        for (s, e) in [(CHUNK as u64 - 10, CHUNK as u64 + 10), (100, 3 * CHUNK as u64 + 5), (5 * CHUNK as u64, 5 * CHUNK as u64 + 123), (7, 8)] {
            assert_eq!(r.range(s, e).unwrap(), &data[s as usize..e as usize]);
        }
    }

    #[test]
    fn wrong_key_tamper_reorder_truncate_fail() {
        let key = Key::from_download_key("k1");
        let p = tmp("c.mcache");
        let data = sample(3 * CHUNK + 50);
        encrypt(&p, &key, &data);
        let orig = std::fs::read(&p).unwrap();

        assert!(Reader::open(&p, &Key::from_download_key("other")).unwrap().chunk(0).is_err());

        // Flip one ciphertext bit in chunk 1.
        let mut t = orig.clone();
        t[HEADER as usize + SEALED as usize + 40] ^= 1;
        std::fs::write(&p, &t).unwrap();
        let mut r = Reader::open(&p, &key).unwrap();
        assert!(r.chunk(0).is_ok());
        assert!(r.chunk(1).is_err());

        // Swap chunks 0 and 1.
        let (h, s) = (HEADER as usize, SEALED as usize);
        let mut t = orig.clone();
        t[h..h + 2 * s].copy_from_slice(&[&orig[h + s..h + 2 * s], &orig[h..h + s]].concat());
        std::fs::write(&p, &t).unwrap();
        let mut r = Reader::open(&p, &key).unwrap();
        assert!(r.chunk(0).is_err() && r.chunk(1).is_err());

        // Drop the last chunk: the new last one was not sealed as last.
        std::fs::write(&p, &orig[..h + 3 * s]).unwrap();
        assert!(Reader::open(&p, &key).unwrap().chunk(2).is_err());
    }

    #[test]
    fn resume_drops_partial_chunk() {
        let key = Key::from_download_key("k1");
        let p = tmp("d.mcache.part");
        let data = sample(4 * CHUNK + 999);
        let mut w = Writer::create(&p, &key).unwrap();
        w.write(&data[..2 * CHUNK + 500]).unwrap();
        drop(w); // interrupted: 2 full chunks on disk, 500 bytes lost
        let f = OpenOptions::new().append(true).open(&p).unwrap();
        (&f).write_all(&[1, 2, 3]).unwrap(); // half-written chunk
        let (mut w, at) = Writer::resume(&p, &key).unwrap();
        assert_eq!(at, 2 * CHUNK as u64);
        w.write(&data[at as usize..]).unwrap();
        w.finish().unwrap();
        assert_eq!(Reader::open(&p, &key).unwrap().range(0, u64::MAX).unwrap(), data);
    }

    #[test]
    fn not_recognisable_as_audio() {
        let key = Key::from_download_key("k1");
        let dir = tmp("x");
        let dir = dir.parent().unwrap();
        // A real AAC/MP4 when ffmpeg is around, else a fake "ftyp" header.
        let plain = dir.join("plain.m4a");
        let made = std::process::Command::new("ffmpeg")
            .args(["-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=3", "-c:a", "aac", "-movflags", "+faststart", "-y"])
            .arg(&plain)
            .status()
            .is_ok_and(|s| s.success());
        let data = if made { std::fs::read(&plain).unwrap() } else { [&[0, 0, 0, 0x20][..], b"ftypM4A ", &sample(5000)].concat() };
        let enc = dir.join("f.mcache");
        encrypt(&enc, &key, &data);
        let b = std::fs::read(&enc).unwrap();
        assert!(!b.starts_with(b"ID3") && &b[4..8] != b"ftyp" && !b.starts_with(b"fLaC") && !b.starts_with(b"OggS"));
        assert!(!b.windows(4).any(|w| w == b"ftyp" || w == b"mdat" || w == b"moov"));

        let ffprobe = Path::new("/usr/bin/ffprobe");
        if !ffprobe.exists() {
            eprintln!("ffprobe not found; skipping probe check");
            return;
        }
        let probe = |p: &Path| std::process::Command::new(ffprobe).args(["-v", "error", "-show_format"]).arg(p).output().unwrap().status.success();
        if made {
            assert!(probe(&plain), "ffprobe should read the plain file");
        }
        assert!(!probe(&enc), "ffprobe must not read the .mcache file");
    }
}
