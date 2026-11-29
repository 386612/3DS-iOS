//! Measurement-only helper: size/time curve of the .32a ZIP writer policies.
//!
//!   cargo run --release -p builder-core --example zip_compression_bench -- \
//!       ROM.cci GamePack.dylib ...
//!
//! Prints CSV: file,policy,output_bytes,seconds. The writer streams into a
//! counting sink, so no large archive is written to disk.

use std::env;
use std::fs::File;
use std::io::{self, BufReader, Write};
use std::time::Instant;

use builder_core::zip::{ZipCompression, ZipWriter};

/// Write sink that only counts bytes; the ZIP writer tracks its own offsets.
struct CountingSink {
    bytes: u64,
}

impl Write for CountingSink {
    fn write(&mut self, buffer: &[u8]) -> io::Result<usize> {
        self.bytes += buffer.len() as u64;
        Ok(buffer.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn main() -> io::Result<()> {
    let files: Vec<String> = env::args().skip(1).collect();
    if files.is_empty() {
        eprintln!("usage: zip_compression_bench FILE...");
        std::process::exit(2);
    }
    println!("file,policy,output_bytes,seconds");
    for path in files {
        for policy in [
            ZipCompression::Stored,
            ZipCompression::Fast,
            ZipCompression::Default,
        ] {
            let source = BufReader::new(File::open(&path)?);
            let sink = CountingSink { bytes: 0 };
            let mut writer = ZipWriter::new(sink);
            let started = Instant::now();
            writer.add_file_with("entry.bin", source, policy)?;
            let sink = writer.finish()?;
            let seconds = started.elapsed().as_secs_f64();
            println!("{path},{policy:?},{},{}", sink.bytes, seconds);
        }
    }
    Ok(())
}
