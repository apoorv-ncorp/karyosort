//! karyosort-rs -- KaryoSort in Rust.
//!
//! Same algorithm and byte-identical output as karyosort.py / karyosort-c:
//!   key   = rank << 56 | start << 20 | (end - start)
//!   value = global byte offset of the line << 24 | line length
//!   stable parallel histogram + scatter into count-weighted per-chromosome buckets,
//!   per-bucket insertion sort (<= tau) or LSD radix over the varying bytes,
//!   parallel gather of the original line bytes into 128 MB windows, written sequentially by a
//!   writer thread (double buffered).
//! In-memory only: exits with status 3 (fallback) if the need exceeds the memory budget, or if a
//! selected line is malformed / outside the bit budget.
//! Runs on Linux, macOS and Windows; the operating-system calls are in `mod plat` below.

use std::fs::File;
use std::io::{BufRead, BufReader};
use std::process::exit;
use std::sync::atomic::{AtomicI64, AtomicUsize, Ordering::Relaxed};
use std::time::Instant;

const SENT: u64 = u64::MAX;
const START_MAX: u64 = (1 << 36) - 1;
const LEN_MAX: u64 = (1 << 20) - 1;
const LINE_MAX: u64 = (1 << 24) - 1;
const MAXK: usize = 255;
const EXIT_FALLBACK: i32 = 3;

/// Raw pointer that may be shared between scoped threads; every use writes disjoint indices.
#[derive(Clone, Copy)]
struct P<T>(*mut T);
unsafe impl<T> Send for P<T> {}
unsafe impl<T> Sync for P<T> {}
impl<T> P<T> {
    #[inline(always)]
    unsafe fn at(self, i: usize) -> *mut T {
        self.0.add(i)
    }
}

/// Dynamic-schedule parallel for with per-thread state.
fn par_for<S, I, F>(n: usize, threads: usize, grain: usize, init: I, f: F)
where
    I: Fn() -> S + Sync,
    F: Fn(&mut S, usize) + Sync,
{
    if n == 0 {
        return;
    }
    let grain = grain.max(1);
    let next = AtomicUsize::new(0);
    let t = threads.min((n + grain - 1) / grain).max(1);
    std::thread::scope(|s| {
        for _ in 0..t {
            s.spawn(|| {
                let mut st = init();
                loop {
                    let i = next.fetch_add(grain, Relaxed);
                    if i >= n {
                        break;
                    }
                    for j in i..(i + grain).min(n) {
                        f(&mut st, j);
                    }
                }
            });
        }
    });
}

fn die(msg: &str) -> ! {
    eprintln!("karyosort-rs: {msg}");
    exit(1)
}

// ------------------------------------------------------------------ platform layer
/// Linux and macOS: one anonymous mapping reserves the address space for all inputs (pages are
/// backed on first touch), plain inputs are mapped straight into it, positional I/O is pread/pwrite.
#[cfg(unix)]
mod plat {
    use std::fs::File;
    use std::os::unix::fs::FileExt;
    use std::os::unix::io::AsRawFd;

    pub fn read_exact_at(f: &File, buf: &mut [u8], off: u64) -> std::io::Result<()> {
        f.read_exact_at(buf, off)
    }

    /// `flush`: start write-back now so dirty pages do not accumulate. Only for outputs that are
    /// large relative to free memory: on a slow disk it makes the write run at disk speed.
    pub fn write_all_at(f: &File, buf: &[u8], off: u64, flush: bool) -> std::io::Result<()> {
        let r = f.write_all_at(buf, off);
        #[cfg(target_os = "linux")]
        if flush {
            unsafe { libc::sync_file_range(f.as_raw_fd(), off as i64, buf.len() as i64, libc::SYNC_FILE_RANGE_WRITE) };
        }
        #[cfg(not(target_os = "linux"))]
        let _ = flush;
        r
    }

    pub fn page_size() -> usize {
        let p = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
        if p > 0 {
            p as usize
        } else {
            4096
        }
    }

    /// Reserve `n` bytes of address space; nothing is allocated until a page is touched.
    pub fn reserve(n: usize) -> Option<*mut u8> {
        let m = unsafe {
            libc::mmap(
                std::ptr::null_mut(),
                n,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_PRIVATE | libc::MAP_ANON | libc::MAP_NORESERVE,
                -1,
                0,
            )
        };
        if m == libc::MAP_FAILED {
            None
        } else {
            Some(m as *mut u8)
        }
    }

    /// Make [p, p + n) of a reserved region usable (no-op: Unix backs pages on first touch).
    pub fn commit(_p: *mut u8, _n: usize) -> bool {
        true
    }

    /// Read-only view of a whole file.
    pub struct Mapped(*mut libc::c_void, usize);
    impl Mapped {
        pub fn bytes(&self) -> &[u8] {
            unsafe { std::slice::from_raw_parts(self.0 as *const u8, self.1) }
        }
    }
    impl Drop for Mapped {
        fn drop(&mut self) {
            unsafe { libc::munmap(self.0, self.1) };
        }
    }
    pub fn map_file(f: &File, n: usize) -> Option<Mapped> {
        let m = unsafe { libc::mmap(std::ptr::null_mut(), n, libc::PROT_READ, libc::MAP_PRIVATE, f.as_raw_fd(), 0) };
        if m == libc::MAP_FAILED {
            return None;
        }
        unsafe { libc::madvise(m, n, libc::MADV_SEQUENTIAL) };
        Some(Mapped(m, n))
    }

    /// Map the first `n` bytes of `f` over [dst, dst + n) (dst page aligned); false if impossible.
    pub fn map_file_at(f: &File, dst: *mut u8, n: usize) -> bool {
        let m = unsafe {
            libc::mmap(dst as *mut _, n, libc::PROT_READ, libc::MAP_PRIVATE | libc::MAP_FIXED, f.as_raw_fd(), 0)
        };
        if m == libc::MAP_FAILED {
            return false;
        }
        unsafe { libc::madvise(m, n, libc::MADV_WILLNEED) };
        true
    }

    #[cfg(target_os = "linux")]
    pub fn mem_available() -> Option<usize> {
        std::fs::read_to_string("/proc/meminfo").ok().and_then(|s| {
            s.lines()
                .find(|l| l.starts_with("MemAvailable:"))
                .and_then(|l| l.split_whitespace().nth(1)?.parse::<usize>().ok())
                .map(|kb| kb * 1024)
        })
    }

    /// macOS: free + inactive + purgeable pages from vm_stat (as in karyosort.py), else half of RAM.
    #[cfg(not(target_os = "linux"))]
    pub fn mem_available() -> Option<usize> {
        if let Ok(o) = std::process::Command::new("vm_stat").output() {
            let t = String::from_utf8_lossy(&o.stdout);
            let page = t
                .split("page size of ")
                .nth(1)
                .and_then(|r| r.split_whitespace().next()?.parse::<usize>().ok())
                .unwrap_or(4096);
            let pages: usize = t
                .lines()
                .filter(|l| {
                    l.starts_with("Pages free:") || l.starts_with("Pages inactive:") || l.starts_with("Pages purgeable:")
                })
                .filter_map(|l| l.split(':').nth(1)?.trim().trim_end_matches('.').parse::<usize>().ok())
                .sum();
            if pages > 0 {
                return Some(pages * page);
            }
        }
        let total = unsafe { libc::sysconf(libc::_SC_PHYS_PAGES) };
        (total > 0).then(|| total as usize * page_size() / 2)
    }
}

/// Windows: VirtualAlloc reserves the region and commits each input's part as it is filled
/// (committed memory counts against the commit limit, so the gzip size estimate is tried first).
#[cfg(windows)]
mod plat {
    use std::ffi::c_void;
    use std::fs::File;
    use std::os::windows::fs::FileExt;

    const MEM_COMMIT: u32 = 0x1000;
    const MEM_RESERVE: u32 = 0x2000;
    const PAGE_READWRITE: u32 = 0x04;

    #[repr(C)]
    struct MemoryStatusEx {
        length: u32,
        memory_load: u32,
        total_phys: u64,
        avail_phys: u64,
        total_page_file: u64,
        avail_page_file: u64,
        total_virtual: u64,
        avail_virtual: u64,
        avail_extended_virtual: u64,
    }

    #[link(name = "kernel32")]
    extern "system" {
        fn VirtualAlloc(addr: *mut c_void, size: usize, alloc_type: u32, protect: u32) -> *mut c_void;
        fn GlobalMemoryStatusEx(buf: *mut MemoryStatusEx) -> i32;
    }

    pub fn read_exact_at(f: &File, mut buf: &mut [u8], mut off: u64) -> std::io::Result<()> {
        while !buf.is_empty() {
            match f.seek_read(buf, off)? {
                0 => return Err(std::io::ErrorKind::UnexpectedEof.into()),
                n => {
                    buf = &mut buf[n..];
                    off += n as u64;
                }
            }
        }
        Ok(())
    }

    pub fn write_all_at(f: &File, mut buf: &[u8], mut off: u64, _flush: bool) -> std::io::Result<()> {
        while !buf.is_empty() {
            match f.seek_write(buf, off)? {
                0 => return Err(std::io::ErrorKind::WriteZero.into()),
                n => {
                    buf = &buf[n..];
                    off += n as u64;
                }
            }
        }
        Ok(())
    }

    pub fn page_size() -> usize {
        4096
    }

    pub fn reserve(n: usize) -> Option<*mut u8> {
        let m = unsafe { VirtualAlloc(std::ptr::null_mut(), n, MEM_RESERVE, PAGE_READWRITE) };
        (!m.is_null()).then_some(m as *mut u8)
    }

    pub fn commit(p: *mut u8, n: usize) -> bool {
        n == 0 || !unsafe { VirtualAlloc(p as *mut c_void, n, MEM_COMMIT, PAGE_READWRITE) }.is_null()
    }

    pub struct Mapped(Vec<u8>);
    impl Mapped {
        pub fn bytes(&self) -> &[u8] {
            &self.0
        }
    }
    pub fn map_file(f: &File, n: usize) -> Option<Mapped> {
        let mut v = vec![0u8; n];
        read_exact_at(f, &mut v, 0).ok()?;
        Some(Mapped(v))
    }

    pub fn map_file_at(_f: &File, _dst: *mut u8, _n: usize) -> bool {
        false
    }

    pub fn mem_available() -> Option<usize> {
        let mut st: MemoryStatusEx = unsafe { std::mem::zeroed() };
        st.length = std::mem::size_of::<MemoryStatusEx>() as u32;
        (unsafe { GlobalMemoryStatusEx(&mut st) } != 0).then_some(st.avail_phys as usize)
    }
}

struct Timer {
    on: bool,
    t0: Instant,
    tl: Instant,
}
impl Timer {
    fn lap(&mut self, name: &str) {
        if self.on {
            let t = Instant::now();
            eprintln!("  {:<20} {:8.3} s", name, (t - self.tl).as_secs_f64());
            self.tl = t;
        }
    }
}

// ------------------------------------------------------------------ selection + hash table
struct Sel {
    names: Vec<Vec<u8>>,
    mask: usize,
    th: Vec<u64>,
    trank: Vec<i32>,
}

fn poly_hash(s: &[u8]) -> u64 {
    s.iter().fold(0u64, |h, &b| h.wrapping_mul(31).wrapping_add(b as u64))
}

fn load_selection(path: &str) -> Sel {
    let f = File::open(path).unwrap_or_else(|_| die("cannot open selection file"));
    let mut names: Vec<Vec<u8>> = Vec::new();
    for line in BufReader::new(f).split(b'\n') {
        let line = line.unwrap_or_else(|_| die("cannot read selection file"));
        let tok: Vec<u8> = line
            .split(|b| b.is_ascii_whitespace())
            .find(|t| !t.is_empty())
            .map(|t| t.to_vec())
            .unwrap_or_default();
        if tok.is_empty() || tok[0] == b'#' || names.contains(&tok) {
            continue;
        }
        if names.len() >= MAXK {
            eprintln!("karyosort-rs: > {MAXK} chromosomes");
            exit(EXIT_FALLBACK);
        }
        names.push(tok);
    }
    let mut size = 64;
    while size < 4 * names.len() {
        size *= 2;
    }
    let mask = size - 1;
    let mut th = vec![0u64; size];
    let mut trank = vec![-1i32; size];
    for (r, nm) in names.iter().enumerate() {
        let h = poly_hash(nm);
        let mut j = (h as usize) & mask;
        while trank[j] >= 0 {
            j = (j + 1) & mask;
        }
        th[j] = h;
        trank[j] = r as i32;
    }
    Sel { names, mask, th, trank }
}

// ------------------------------------------------------------------ inputs
struct Input {
    path: String,
    gz: bool,
    fsize: usize,
    est: usize,
    cap: usize,
    base: usize,
}

fn gz_estimate(f: &File, csize: usize) -> usize {
    let mut t = [0u8; 4];
    if csize >= 18 && plat::read_exact_at(f, &mut t, (csize - 4) as u64).is_err() {
        t = [0; 4];
    }
    let mut isz = u32::from_le_bytes(t) as u64;
    while isz < 2 * csize as u64 {
        isz += 1 << 32;
    }
    if isz <= 12 * csize as u64 {
        isz as usize
    } else {
        4 * csize
    }
}

/// Decompress all gzip members of `path` into dst; None if dst is too small.
fn gunzip_into(path: &str, dst: &mut [u8]) -> Option<usize> {
    use libdeflate_sys::*;
    let f = File::open(path).unwrap_or_else(|_| die("cannot open input"));
    let csize = f.metadata().map(|m| m.len() as usize).unwrap_or(0);
    if csize == 0 {
        return Some(0);
    }
    let mapped = plat::map_file(&f, csize).unwrap_or_else(|| die("cannot read input"));
    let inp = mapped.bytes();
    let d = unsafe { libdeflate_alloc_decompressor() };
    let (mut ip, mut op) = (0usize, 0usize);
    let mut ok = true;
    while ip < csize {
        if inp[ip] != 0x1f {
            if inp[ip..].iter().all(|&b| b == 0) {
                break;
            }
            die("trailing garbage after gzip data");
        }
        let (mut ain, mut aout) = (0usize, 0usize);
        let r = unsafe {
            libdeflate_gzip_decompress_ex(
                d,
                inp[ip..].as_ptr() as *const _,
                csize - ip,
                dst[op..].as_mut_ptr() as *mut _,
                dst.len() - op,
                &mut ain,
                &mut aout,
            )
        };
        if r == libdeflate_result_LIBDEFLATE_INSUFFICIENT_SPACE {
            ok = false;
            break;
        }
        if r != libdeflate_result_LIBDEFLATE_SUCCESS {
            die("corrupt gzip input");
        }
        ip += ain;
        op += aout;
    }
    unsafe { libdeflate_free_decompressor(d) };
    drop(mapped);
    if ok {
        Some(op)
    } else {
        None
    }
}

// ------------------------------------------------------------------ sort helpers
fn insertion(k: &mut [u64], v: &mut [u64]) {
    for i in 1..k.len() {
        let (kk, vv) = (k[i], v[i]);
        let mut j = i;
        while j > 0 && k[j - 1] > kk {
            k[j] = k[j - 1];
            v[j] = v[j - 1];
            j -= 1;
        }
        k[j] = kk;
        v[j] = vv;
    }
}

/// Stable LSD radix (8-bit digits) over the bytes that vary within k.
fn radix(k: &mut [u64], v: &mut [u64], sk: &mut Vec<u64>, sv: &mut Vec<u64>) {
    let n = k.len();
    let k0 = k[0];
    let diff = k.iter().fold(0u64, |d, &x| d | (x ^ k0));
    if sk.len() < n {
        sk.resize(n, 0);
        sv.resize(n, 0);
    }
    let (mut ak, mut av): (&mut [u64], &mut [u64]) = (k, v);
    let (mut bk, mut bv): (&mut [u64], &mut [u64]) = (&mut sk[..n], &mut sv[..n]);
    let mut swapped = false;
    let mut cnt = [0usize; 257];
    for shift in (0..64).step_by(8) {
        if (diff >> shift) & 0xFF == 0 {
            continue;
        }
        cnt.iter_mut().for_each(|c| *c = 0);
        for &x in ak.iter() {
            cnt[((x >> shift) & 0xFF) as usize + 1] += 1;
        }
        for d in 0..256 {
            cnt[d + 1] += cnt[d];
        }
        for i in 0..n {
            let d = ((ak[i] >> shift) & 0xFF) as usize;
            let p = cnt[d];
            cnt[d] += 1;
            bk[p] = ak[i];
            bv[p] = av[i];
        }
        std::mem::swap(&mut ak, &mut bk);
        std::mem::swap(&mut av, &mut bv);
        swapped = !swapped;
    }
    if swapped {
        // the sorted data is in the scratch buffers; copy back into the caller's slices
        bk.copy_from_slice(ak);
        bv.copy_from_slice(av);
    }
}

fn parse_size(s: &str) -> usize {
    let s = s.trim();
    let (num, mul) = match s.chars().last().map(|c| c.to_ascii_uppercase()) {
        Some('K') => (&s[..s.len() - 1], 1u64 << 10),
        Some('M') => (&s[..s.len() - 1], 1u64 << 20),
        Some('G') => (&s[..s.len() - 1], 1u64 << 30),
        Some('T') => (&s[..s.len() - 1], 1u64 << 40),
        _ => (s, 1u64),
    };
    (num.parse::<f64>().unwrap_or_else(|_| die("bad --mem value")) * mul as f64) as usize
}

fn mem_available() -> usize {
    plat::mem_available().unwrap_or(8 << 30)
}

fn usage() -> ! {
    eprintln!(
        "usage: karyosort-rs -c SELECTION --output OUT [-j THREADS] [-m MEM] [--coarse 4096] [--tau 32]\n\
         \x20              [--timings] [--stats] INPUT.bed[.gz]...\n\
         Keeps the lines whose chromosome is in SELECTION and sorts them in that order, then by start\n\
         and end (ties keep input order). In memory only: exit status 3 means the input is too large\n\
         or outside the fast path; use `karyosort` (Python) for those inputs.\n\
         karyosort-rs --version | --help"
    );
    exit(2)
}

// ------------------------------------------------------------------ main
fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (mut selp, mut outp) = (None::<String>, None::<String>);
    let mut threads = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(1);
    let (mut coarse, mut tau) = (4096i64, 32usize);
    let (mut budget, mut timings, mut stats) = (0usize, false, false);
    let mut ins: Vec<String> = Vec::new();
    let mut i = 1;
    while i < args.len() {
        let a = args[i].as_str();
        let mut val = || {
            i += 1;
            args.get(i).cloned().unwrap_or_else(|| usage())
        };
        match a {
            "-c" => selp = Some(val()),
            "--output" => outp = Some(val()),
            "-j" => threads = val().parse().unwrap_or_else(|_| usage()),
            "-m" | "--mem" => budget = parse_size(&val()),
            "--coarse" => coarse = val().parse().unwrap_or_else(|_| usage()),
            "--tau" => tau = val().parse().unwrap_or_else(|_| usage()),
            "--timings" => timings = true,
            "--stats" => stats = true,
            "-V" | "--version" => {
                println!("karyosort-rs {}", env!("CARGO_PKG_VERSION"));
                exit(0)
            }
            "-h" | "--help" => usage(),
            _ if a.starts_with('-') && a.len() > 1 => usage(),
            _ => ins.push(a.to_string()),
        }
        i += 1;
    }
    let (selp, outp) = match (selp, outp) {
        (Some(s), Some(o)) if !ins.is_empty() => (s, o),
        _ => usage(),
    };
    let threads = threads.max(1);
    if budget == 0 {
        budget = mem_available() / 2;
    }
    let mut tm = Timer { on: timings, t0: Instant::now(), tl: Instant::now() };

    let sel = load_selection(&selp);
    let k = sel.names.len();

    // ---- reserve one virtual region for all inputs
    let pg = plat::page_size();
    let mut inputs: Vec<Input> = Vec::new();
    let (mut total_cap, mut est_text) = (0usize, 0usize);
    for p in &ins {
        let f = File::open(p).unwrap_or_else(|_| {
            eprintln!("karyosort-rs: input not found: {p}");
            exit(1)
        });
        let fsize = f.metadata().map(|m| m.len() as usize).unwrap_or(0);
        let mut m = [0u8; 2];
        let gz = fsize >= 2 && plat::read_exact_at(&f, &mut m, 0).is_ok() && m == [0x1f, 0x8b];
        let est = if gz { gz_estimate(&f, fsize) } else { fsize };
        let c = if gz { est.max(32 * fsize) + (1 << 20) } else { fsize + 1 };
        let c = (c + pg - 1) / pg * pg + pg;
        inputs.push(Input { path: p.clone(), gz, fsize, est, cap: c, base: total_cap });
        total_cap += c;
        est_text += est;
    }
    if est_text > budget {
        eprintln!(
            "karyosort-rs: input text (~{:.2} GB) exceeds the memory budget ({:.2} GB); use karyosort.py (external mode)",
            est_text as f64 / 1e9,
            budget as f64 / 1e9
        );
        exit(EXIT_FALLBACK);
    }
    if total_cap as u64 > (1u64 << 40) - 1 {
        die("inputs too large for 40-bit offsets");
    }
    let base: *mut u8 = plat::reserve(total_cap).unwrap_or_else(|| die("cannot reserve address space"));
    let bp = P(base);
    let lens: Vec<AtomicUsize> = (0..inputs.len()).map(|_| AtomicUsize::new(0)).collect();
    let err = AtomicUsize::new(0);
    par_for(inputs.len(), threads, 1, || (), |_, i| {
        let inp = &inputs[i];
        let at = unsafe { bp.at(inp.base) };
        // only the committed part of the region is ever turned into a slice
        let dst = |n: usize| unsafe { std::slice::from_raw_parts_mut(at, n) };
        let mut len = 0usize;
        if inp.gz {
            // Unix: one attempt with the whole capacity. Windows: commit the size estimate first,
            // and the whole capacity only if the data turn out larger.
            let full = inp.cap - 1;
            let first = if cfg!(windows) { (inp.est + (1 << 20)).min(full) } else { full };
            let mut got = None;
            for lim in [first, full] {
                if !plat::commit(at, lim + 1) {
                    err.store(3, Relaxed);
                    return;
                }
                got = gunzip_into(&inp.path, dst(lim));
                if got.is_some() || lim == full {
                    break;
                }
            }
            match got {
                Some(n) => len = n,
                None => {
                    err.store(1, Relaxed);
                    return;
                }
            }
        } else if inp.fsize > 0 {
            let f = File::open(&inp.path).unwrap_or_else(|_| die("cannot open input"));
            let mut last = [0u8; 1];
            if plat::read_exact_at(&f, &mut last, (inp.fsize - 1) as u64).is_err() {
                err.store(2, Relaxed);
                return;
            }
            // a newline-terminated file is mapped in place (Unix); otherwise it is read
            if !(last[0] == b'\n' && plat::map_file_at(&f, at, inp.fsize)) {
                if !plat::commit(at, inp.fsize + 1) {
                    err.store(3, Relaxed);
                    return;
                }
                if plat::read_exact_at(&f, dst(inp.fsize), 0).is_err() {
                    err.store(2, Relaxed);
                    return;
                }
            }
            len = inp.fsize;
        }
        if len > 0 && unsafe { *bp.at(inp.base + len - 1) } != b'\n' {
            unsafe { *bp.at(inp.base + len) = b'\n' };
            len += 1;
        }
        lens[i].store(len, Relaxed);
    });
    match err.load(Relaxed) {
        1 => die("gzip output larger than the reserved size"),
        2 => die("cannot read input"),
        3 => die("cannot allocate memory for the input"),
        _ => {}
    }
    let s_bytes: usize = lens.iter().map(|l| l.load(Relaxed)).sum();
    tm.lap("read+decompress");

    // ---- chunks aligned to line starts, in input order
    let target = (s_bytes / (4 * threads) + 1).max(1 << 20);
    let (mut cb, mut ce) = (Vec::<usize>::new(), Vec::<usize>::new());
    for (inp, l) in inputs.iter().zip(&lens) {
        let (mut a, z) = (inp.base, inp.base + l.load(Relaxed));
        while a < z {
            let mut e = a + target;
            if e >= z {
                e = z;
            } else {
                let tail = unsafe { std::slice::from_raw_parts(bp.at(e), z - e) };
                e = memchr::memchr(b'\n', tail).map(|q| e + q + 1).unwrap_or(z);
            }
            cb.push(a);
            ce.push(e);
            a = e;
        }
    }
    let nch = cb.len();
    let nl: Vec<AtomicUsize> = (0..nch).map(|_| AtomicUsize::new(0)).collect();
    par_for(nch, threads, 1, || (), |_, c| {
        let s = unsafe { std::slice::from_raw_parts(bp.at(cb[c]), ce[c] - cb[c]) };
        nl[c].store(memchr::memchr_iter(b'\n', s).count(), Relaxed);
    });
    let mut lstart = vec![0usize; nch + 1];
    for c in 0..nch {
        lstart[c + 1] = lstart[c] + nl[c].load(Relaxed);
    }
    let l_total = lstart[nch];
    let need = s_bytes as f64 + 32.0 * l_total as f64 + (256u64 << 20) as f64;
    if need > budget as f64 {
        eprintln!(
            "karyosort-rs: estimated need {:.2} GB exceeds the memory budget {:.2} GB; use karyosort.py (external mode)",
            need / 1e9,
            budget as f64 / 1e9
        );
        exit(EXIT_FALLBACK);
    }

    // ---- parse
    let mut keys = vec![0u64; l_total.max(1)];
    let mut vals = vec![0u64; l_total.max(1)];
    let mut cnt = vec![0i64; nch * k + 1];
    let mut mxs = vec![0i64; nch * k + 1];
    let nbad = AtomicI64::new(0);
    {
        let (kp, vp, cp, mp) = (P(keys.as_mut_ptr()), P(vals.as_mut_ptr()), P(cnt.as_mut_ptr()), P(mxs.as_mut_ptr()));
        let sel = &sel;
        par_for(nch, threads, 1, || (), |_, c| unsafe {
            let buf = bp.at(0) as *const u8; // method call captures the whole Send/Sync wrapper
            let (mut p, end, mut i) = (cb[c], ce[c], lstart[c]);
            let mut bad = 0i64;
            while p < end {
                let ls = p;
                let mut h = 0u64;
                while *buf.add(p) != b'\t' && *buf.add(p) != b'\n' {
                    h = h.wrapping_mul(31).wrapping_add(*buf.add(p) as u64);
                    p += 1;
                }
                let clen = p - ls;
                let mut rank: i32 = -1;
                if *buf.add(p) == b'\t' {
                    let mut j = (h as usize) & sel.mask;
                    while sel.trank[j] >= 0 {
                        let r = sel.trank[j] as usize;
                        if sel.th[j] == h
                            && sel.names[r].len() == clen
                            && std::slice::from_raw_parts(buf.add(ls), clen) == sel.names[r].as_slice()
                        {
                            rank = r as i32;
                            break;
                        }
                        j = (j + 1) & sel.mask;
                    }
                }
                let mut key = SENT;
                if rank >= 0 {
                    p += 1;
                    let (mut s, mut e, mut nd) = (0u64, 0u64, 0u32);
                    while (*buf.add(p)).is_ascii_digit() {
                        s = s.wrapping_mul(10).wrapping_add((*buf.add(p) - b'0') as u64);
                        p += 1;
                        nd += 1;
                    }
                    let mut good = nd > 0 && nd <= 11 && *buf.add(p) == b'\t';
                    if good {
                        p += 1;
                        nd = 0;
                        while (*buf.add(p)).is_ascii_digit() {
                            e = e.wrapping_mul(10).wrapping_add((*buf.add(p) - b'0') as u64);
                            p += 1;
                            nd += 1;
                        }
                        let ch = *buf.add(p);
                        good = nd > 0 && nd <= 11 && (ch == b'\t' || ch == b'\n' || ch == b'\r');
                    }
                    if !good || e < s || s > START_MAX || e - s > LEN_MAX {
                        bad += 1;
                    } else {
                        let r = rank as usize;
                        key = (r as u64) << 56 | s << 20 | (e - s);
                        *cp.at(c * k + r) += 1;
                        if s as i64 > *mp.at(c * k + r) {
                            *mp.at(c * k + r) = s as i64;
                        }
                    }
                }
                let rest = std::slice::from_raw_parts(buf.add(p), end - p);
                p += memchr::memchr(b'\n', rest).unwrap_or(rest.len() - 1) + 1;
                let ll = (p - ls) as u64;
                if ll > LINE_MAX {
                    bad += 1;
                    key = SENT;
                }
                *kp.at(i) = key;
                *vp.at(i) = (ls as u64) << 24 | ll;
                i += 1;
            }
            if bad > 0 {
                nbad.fetch_add(bad, Relaxed);
            }
        });
    }
    let nbad = nbad.load(Relaxed);
    if nbad > 0 {
        eprintln!("karyosort-rs: fast path not applicable ({nbad} malformed / out-of-budget lines); use fallback");
        exit(EXIT_FALLBACK);
    }
    tm.lap("count+parse");

    // ---- bucket plan (count-weighted karyotype prior)
    let (mut n_c, mut m_c) = (vec![0i64; k.max(1)], vec![0i64; k.max(1)]);
    for c in 0..nch {
        for r in 0..k {
            n_c[r] += cnt[c * k + r];
            m_c[r] = m_c[r].max(mxs[c * k + r]);
        }
    }
    let n: i64 = n_c.iter().sum();
    let bc = (n / coarse.max(1)).max(1);
    let (mut cbk, mut cbase, mut f) = (vec![0i64; k.max(1)], vec![0i64; k + 1], vec![0f64; k.max(1)]);
    for r in 0..k {
        cbk[r] = if n_c[r] > 0 {
            ((bc as f64 * n_c[r] as f64 / n.max(1) as f64).round_ties_even() as i64).max(1)
        } else {
            0
        };
        f[r] = cbk[r] as f64 / (m_c[r] as f64 + 1.0);
        cbase[r + 1] = cbase[r] + cbk[r];
    }
    let b_tot = (cbase[k].max(1)) as usize;
    let bucket = |key: u64| -> usize {
        let r = (key >> 56) as usize;
        let s = ((key >> 20) & START_MAX) as i64;
        let mut b = (s as f64 * f[r]) as i64;
        if b >= cbk[r] {
            b = cbk[r] - 1;
        }
        (cbase[r] + b) as usize
    };

    // ---- histogram per chunk, prefix sums (bucket-major => stable), scatter
    let mut hist = vec![0i64; nch * b_tot];
    {
        let hp = P(hist.as_mut_ptr());
        let keys = &keys;
        par_for(nch, threads, 1, || (), |_, c| unsafe {
            for i in lstart[c]..lstart[c + 1] {
                let kk = keys[i];
                if kk != SENT {
                    *hp.at(c * b_tot + bucket(kk)) += 1;
                }
            }
        });
    }
    let mut bstart = vec![0usize; b_tot + 1];
    let mut btot = vec![0usize; b_tot];
    for b in 0..b_tot {
        let mut acc = bstart[b] as i64;
        for c in 0..nch {
            let x = hist[c * b_tot + b];
            hist[c * b_tot + b] = acc;
            acc += x;
        }
        btot[b] = acc as usize - bstart[b];
        bstart[b + 1] = acc as usize;
    }
    let nn = n as usize;
    let mut ok = vec![0u64; nn.max(1)];
    let mut ov = vec![0u64; nn.max(1)];
    {
        let (hp, okp, ovp) = (P(hist.as_mut_ptr()), P(ok.as_mut_ptr()), P(ov.as_mut_ptr()));
        let (keys, vals) = (&keys, &vals);
        par_for(nch, threads, 1, || (), |_, c| unsafe {
            for i in lstart[c]..lstart[c + 1] {
                let kk = keys[i];
                if kk == SENT {
                    continue;
                }
                let d = hp.at(c * b_tot + bucket(kk));
                let j = *d as usize;
                *d += 1;
                *okp.at(j) = kk;
                *ovp.at(j) = vals[i];
            }
        });
    }
    drop(keys);
    drop(vals);
    drop(hist);
    tm.lap("bucket+scatter");

    // ---- sort every bucket
    let maxb = btot.iter().copied().max().unwrap_or(0);
    {
        let (okp, ovp) = (P(ok.as_mut_ptr()), P(ov.as_mut_ptr()));
        let (bstart, btot) = (&bstart, &btot);
        par_for(b_tot, threads, 16, || (Vec::<u64>::new(), Vec::<u64>::new()), |sc, b| unsafe {
            let m = btot[b];
            if m <= 1 {
                return;
            }
            let ks = std::slice::from_raw_parts_mut(okp.at(bstart[b]), m);
            let vs = std::slice::from_raw_parts_mut(ovp.at(bstart[b]), m);
            if m <= tau {
                insertion(ks, vs);
            } else {
                radix(ks, vs, &mut sc.0, &mut sc.1);
            }
        });
    }
    drop(ok);
    tm.lap("sort");

    // ---- output: byte offsets per bucket
    let ob: Vec<AtomicUsize> = (0..b_tot).map(|_| AtomicUsize::new(0)).collect();
    par_for(b_tot, threads, 64, || (), |_, b| {
        let s: u64 = ov[bstart[b]..bstart[b] + btot[b]].iter().map(|v| v & LINE_MAX).sum();
        ob[b].store(s as usize, Relaxed);
    });
    let mut obyte = vec![0usize; b_tot + 1];
    for b in 0..b_tot {
        obyte[b + 1] = obyte[b] + ob[b].load(Relaxed);
    }
    let out = std::sync::Arc::new(File::create(&outp).unwrap_or_else(|_| die("cannot open output")));
    // Parallel gather, SEQUENTIAL write: ~2 MB parts are gathered by all threads into a ~128 MB
    // window while one writer thread streams the previous window to disk in file order (double
    // buffering).  Scattered parallel positional writes were 5-10x slower once the output exceeds
    // the page cache (random I/O on the WSL2 virtual disk).
    let (part, window) = (2usize << 20, 128usize << 20);
    let mut pb = vec![0usize];
    for b in 1..b_tot {
        if obyte[b] - obyte[*pb.last().unwrap()] >= part {
            pb.push(b);
        }
    }
    pb.push(b_tot);
    let np = pb.len() - 1;
    let mut wq = vec![0usize];
    for q in 1..np {
        if obyte[pb[q]] - obyte[pb[*wq.last().unwrap()]] >= window {
            wq.push(q);
        }
    }
    wq.push(np);
    let wcap = (0..wq.len() - 1).map(|w| obyte[pb[wq[w + 1]]] - obyte[pb[wq[w]]]).max().unwrap_or(0).max(1);
    let mut spare: Vec<Vec<u8>> = vec![vec![0u8; wcap], vec![0u8; wcap]];
    let mut writer: Option<std::thread::JoinHandle<(Vec<u8>, bool)>> = None;
    let mut werr = false;
    // early write-back only for outputs larger than a quarter of available memory (see plat::write_all_at)
    let flush_early = obyte[b_tot] > mem_available() / 4;
    for w in 0..wq.len() - 1 {
        let off0 = obyte[pb[wq[w]]];
        let n = obyte[pb[wq[w + 1]]] - off0;
        let mut buf = spare.pop().unwrap();
        {
            let dp = P(buf.as_mut_ptr());
            let (ov, obyte, bstart, pb) = (&ov, &obyte, &bstart, &pb);
            par_for(wq[w + 1] - wq[w], threads, 1, || (), |_, qi| unsafe {
                let q = wq[w] + qi;
                let mut o = obyte[pb[q]] - off0;
                for &v in &ov[bstart[pb[q]]..bstart[pb[q + 1]]] {
                    let ln = (v & LINE_MAX) as usize;
                    std::ptr::copy_nonoverlapping(bp.at((v >> 24) as usize) as *const u8, dp.at(o), ln);
                    o += ln;
                }
            });
        }
        if let Some(h) = writer.take() {
            let (b, e) = h.join().unwrap_or_else(|_| die("writer thread panicked"));
            werr |= e;
            spare.push(b);
        }
        if n > 0 {
            let f = std::sync::Arc::clone(&out);
            writer = Some(std::thread::spawn(move || {
                let e = plat::write_all_at(&f, &buf[..n], off0 as u64, flush_early).is_err();
                (buf, e)
            }));
        } else {
            spare.push(buf);
        }
    }
    if let Some(h) = writer.take() {
        werr |= h.join().unwrap_or_else(|_| die("writer thread panicked")).1;
    }
    if werr {
        die("write failed");
    }
    drop(out);
    tm.lap("gather+write");

    if timings {
        eprintln!("  {:<20} {:8.3} s", "TOTAL (in-process)", tm.t0.elapsed().as_secs_f64());
    }
    if stats {
        let q = 1.0 / b_tot as f64;
        let chi: f64 = btot
            .iter()
            .map(|&x| {
                let p = x as f64 / n.max(1) as f64;
                (p - q) * (p - q) / q
            })
            .sum();
        eprintln!(
            "  stats: N={n} buckets={b_tot} chi2={chi:.4} max_bucket={maxb} lines={l_total} text={s_bytes}"
        );
    }
    println!("{outp}");
}
