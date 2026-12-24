/*
 * karyosort.c -- KaryoSort in C11 + OpenMP.
 *
 * Same algorithm and output as karyosort.py (byte-identical to `LC_ALL=C sort -s` on the
 * rank-decorated lines):
 *   key   = rank << 56 | start << 20 | (end - start)           (Lemma 1 of the manuscript)
 *   value = global byte offset of the line << 24 | line length
 *   stable parallel histogram + scatter into count-weighted per-chromosome buckets,
 *   per-bucket insertion sort (<= tau) or LSD radix on the varying bytes,
 *   parallel gather of the original line bytes into 128 MB windows, written sequentially by a
 *   writer thread (double buffered).
 * In-memory only: if the estimated need exceeds the budget, or a line is malformed / outside the
 * bit budget, it exits with status 3 so the caller can fall back to karyosort.py / the shell engine.
 *
 * Inputs: plain BED (mmap'ed in place) or gzip (libdeflate, one thread per file, any number of
 * gzip members).  All inputs live in one reserved virtual address range so a line is addressed by a
 * single 40-bit global offset.
 *
 * Build: see native/build.sh   (gcc -O3 -march=native -fopenmp karyosort.c libdeflate.a)
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <omp.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "libdeflate.h"

typedef uint64_t u64;
typedef int64_t i64;
typedef uint8_t u8;

#define SENT UINT64_MAX
#define MAXK 255
#define EXIT_FALLBACK 3
#define START_MAX ((1ULL << 36) - 1)
#define LEN_MAX ((1ULL << 20) - 1)
#define LINE_MAX_LEN ((1ULL << 24) - 1)
#define OFF_MAX ((1ULL << 40) - 1)

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec * 1e-9;
}
static int g_timings = 0;
static double g_t0, g_tl;
static void lap(const char *name) {
    if (!g_timings) return;
    double t = now();
    fprintf(stderr, "  %-20s %8.3f s\n", name, t - g_tl);
    g_tl = t;
}
static void die(const char *msg) {
    fprintf(stderr, "karyosort-c: %s\n", msg);
    exit(1);
}
static void *xmalloc(size_t n) {
    void *p = malloc(n ? n : 1);
    if (!p) die("out of memory");
    return p;
}
static void *xcalloc(size_t n, size_t s) {
    void *p = calloc(n ? n : 1, s ? s : 1);
    if (!p) die("out of memory");
    return p;
}

/* ------------------------------------------------------------------ selection + hash table */
typedef struct {
    int K;
    u8 *blob;
    int name_off[MAXK + 1], name_len[MAXK + 1];
    int size, mask;
    u64 *th;
    int *trank, *tlen, *toff;
} Sel;

static u64 poly_hash(const u8 *s, size_t n) {
    u64 h = 0;
    for (size_t i = 0; i < n; i++) h = h * 31 + s[i];
    return h;
}

static void load_selection(const char *path, Sel *S) {
    FILE *f = fopen(path, "rb");
    if (!f) die("cannot open selection file");
    S->K = 0;
    S->blob = xmalloc(1 << 20);
    int bo = 0;
    char *line = NULL;
    size_t cap = 0;
    ssize_t n;
    while ((n = getline(&line, &cap, f)) >= 0) {
        char *p = line, *e = line + n;
        while (p < e && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n' || *p == '\f' || *p == '\v')) p++;
        if (p == e || *p == '#') continue;
        char *q = p;
        while (q < e && !(*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n' || *q == '\f' || *q == '\v')) q++;
        int len = (int)(q - p), dup = 0;
        for (int r = 0; r < S->K && !dup; r++)
            dup = S->name_len[r] == len && memcmp(S->blob + S->name_off[r], p, len) == 0;
        if (dup) continue;
        if (S->K >= MAXK) { fclose(f); free(line); fprintf(stderr, "karyosort-c: > %d chromosomes\n", MAXK); exit(EXIT_FALLBACK); }
        if (bo + len > (1 << 20)) die("selection file too large");
        memcpy(S->blob + bo, p, len);
        S->name_off[S->K] = bo;
        S->name_len[S->K] = len;
        bo += len;
        S->K++;
    }
    free(line);
    fclose(f);
    S->size = 64;
    while (S->size < 4 * S->K) S->size *= 2;
    S->mask = S->size - 1;
    S->th = xcalloc(S->size, sizeof(u64));
    S->trank = xmalloc(S->size * sizeof(int));
    S->tlen = xcalloc(S->size, sizeof(int));
    S->toff = xcalloc(S->size, sizeof(int));
    for (int j = 0; j < S->size; j++) S->trank[j] = -1;
    for (int r = 0; r < S->K; r++) {
        u64 h = poly_hash(S->blob + S->name_off[r], S->name_len[r]);
        int j = (int)(h & S->mask);
        while (S->trank[j] >= 0) j = (j + 1) & S->mask;
        S->th[j] = h;
        S->trank[j] = r;
        S->tlen[j] = S->name_len[r];
        S->toff[j] = S->name_off[r];
    }
}

/* ------------------------------------------------------------------ inputs */
typedef struct {
    const char *path;
    int gz;
    size_t fsize;   /* file size */
    size_t cap;     /* reserved bytes in the global region */
    size_t base;    /* offset of this file's text in the global region */
    size_t len;     /* text bytes (always ends with '\n' if > 0) */
} Input;

/* Uncompressed-size estimate of a gzip file.  ISIZE is the size mod 2^32 of the LAST member only:
 * lift it above 2x the compressed size; if that is implausible (multi-member files), use 4x. */
static size_t gz_estimate(const char *path, size_t csize) {
    int fd = open(path, O_RDONLY);
    u8 t[4] = {0, 0, 0, 0};
    if (fd >= 0 && csize >= 18) {
        if (pread(fd, t, 4, (off_t)csize - 4) != 4) memset(t, 0, 4);
    }
    if (fd >= 0) close(fd);
    u64 isz = (u64)t[0] | (u64)t[1] << 8 | (u64)t[2] << 16 | (u64)t[3] << 24;
    while (isz < 2 * (u64)csize) isz += 1ULL << 32;
    return isz <= 12 * (u64)csize ? (size_t)isz : 4 * csize;
}

static int is_gz(const char *path) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    u8 m[2] = {0, 0};
    ssize_t r = read(fd, m, 2);
    close(fd);
    return r == 2 && m[0] == 0x1f && m[1] == 0x8b;
}

/* Decompress every gzip member of `path` into dst[0:cap); returns bytes written or (size_t)-1 if
 * cap is too small. */
static size_t gunzip_into(const char *path, size_t csize, u8 *dst, size_t cap) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) die("cannot open input");
    u8 *in = mmap(NULL, csize, PROT_READ, MAP_PRIVATE, fd, 0);
    if (in == MAP_FAILED) die("mmap failed");
    madvise(in, csize, MADV_SEQUENTIAL);
    struct libdeflate_decompressor *d = libdeflate_alloc_decompressor();
    size_t ip = 0, op = 0;
    while (ip < csize) {
        if (in[ip] != 0x1f) { /* trailing padding */
            size_t z = ip;
            while (z < csize && in[z] == 0) z++;
            if (z == csize) break;
            die("trailing garbage after gzip data");
        }
        size_t ain = 0, aout = 0;
        enum libdeflate_result r = libdeflate_gzip_decompress_ex(d, in + ip, csize - ip, dst + op, cap - op, &ain, &aout);
        if (r == LIBDEFLATE_INSUFFICIENT_SPACE) { op = (size_t)-1; break; }
        if (r != LIBDEFLATE_SUCCESS) die("corrupt gzip input");
        ip += ain;
        op += aout;
    }
    libdeflate_free_decompressor(d);
    munmap(in, csize);
    close(fd);
    return op;
}

/* ------------------------------------------------------------------ sorting helpers */
static void insertion(u64 *k, u64 *v, i64 lo, i64 hi) {
    for (i64 i = lo + 1; i < hi; i++) {
        u64 kk = k[i], vv = v[i];
        i64 j = i - 1;
        while (j >= lo && k[j] > kk) { k[j + 1] = k[j]; v[j + 1] = v[j]; j--; }
        k[j + 1] = kk;
        v[j + 1] = vv;
    }
}

/* stable LSD radix (8-bit digits) over the bytes that vary within k[lo:hi]; scratch has hi-lo slots */
static void radix(u64 *k, u64 *v, i64 lo, i64 hi, u64 *sk, u64 *sv) {
    i64 n = hi - lo;
    u64 diff = 0, k0 = k[lo];
    for (i64 i = lo; i < hi; i++) diff |= k[i] ^ k0;
    u64 *ak = k + lo, *av = v + lo, *bk = sk, *bv = sv;
    int in_scratch = 0;
    i64 cnt[257];
    for (int shift = 0; shift < 64; shift += 8) {
        if (((diff >> shift) & 0xFF) == 0) continue;
        memset(cnt, 0, sizeof cnt);
        for (i64 i = 0; i < n; i++) cnt[((ak[i] >> shift) & 0xFF) + 1]++;
        for (int d = 0; d < 256; d++) cnt[d + 1] += cnt[d];
        for (i64 i = 0; i < n; i++) {
            i64 p = cnt[(ak[i] >> shift) & 0xFF]++;
            bk[p] = ak[i];
            bv[p] = av[i];
        }
        u64 *t = ak; ak = bk; bk = t;
        t = av; av = bv; bv = t;
        in_scratch ^= 1;
    }
    if (in_scratch) {
        memcpy(k + lo, ak, n * sizeof(u64));
        memcpy(v + lo, av, n * sizeof(u64));
    }
}

typedef struct {
    int fd;
    const u8 *buf;
    size_t n;
    off_t off;
    int err;
    int flush;   /* start write-back after this window (outputs large relative to free memory) */
} WriteJob;

static void *write_job(void *arg) {
    WriteJob *j = arg;
    size_t w = 0;
    while (w < j->n) {
        ssize_t r = pwrite(j->fd, j->buf + w, j->n - w, j->off + (off_t)w);
        if (r <= 0) { j->err = 1; return NULL; }
        w += (size_t)r;
    }
    /* start write-back now so dirty pages do not accumulate; only for outputs that are large
     * relative to free memory, because on a slow disk it makes the write run at disk speed */
    if (j->flush) sync_file_range(j->fd, j->off, (off_t)j->n, SYNC_FILE_RANGE_WRITE);
    return NULL;
}

static size_t parse_size(const char *s) {
    char *e;
    double x = strtod(s, &e);
    switch (*e) {
        case 'k': case 'K': x *= 1024; break;
        case 'm': case 'M': x *= 1024.0 * 1024; break;
        case 'g': case 'G': x *= 1024.0 * 1024 * 1024; break;
        case 't': case 'T': x *= 1024.0 * 1024 * 1024 * 1024; break;
        default: break;
    }
    return (size_t)x;
}

static size_t mem_available(void) {
    FILE *f = fopen("/proc/meminfo", "r");
    char key[64];
    unsigned long long v;
    size_t r = 0;
    if (!f) return (size_t)8 << 30;
    while (fscanf(f, "%63s %llu kB\n", key, &v) == 2)
        if (!strcmp(key, "MemAvailable:")) { r = (size_t)v * 1024; break; }
    fclose(f);
    return r ? r : (size_t)8 << 30;
}

static void usage(void) {
    fprintf(stderr,
            "usage: karyosort-c -c SELECTION --output OUT [-j THREADS] [-m MEM] [--coarse 4096] [--tau 32]\n"
            "              [--timings] [--stats] INPUT.bed[.gz]...\n");
    exit(2);
}

/* ------------------------------------------------------------------ main */
int main(int argc, char **argv) {
    const char *selp = NULL, *outp = NULL;
    int threads = (int)sysconf(_SC_NPROCESSORS_ONLN), stats = 0;
    i64 coarse = 4096, tau = 32;
    size_t budget = 0;
    const char *ins[4096];
    int nin = 0;
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (!strcmp(a, "-c") && i + 1 < argc) selp = argv[++i];
        else if (!strcmp(a, "--output") && i + 1 < argc) outp = argv[++i];
        else if (!strcmp(a, "-j") && i + 1 < argc) threads = atoi(argv[++i]);
        else if ((!strcmp(a, "-m") || !strcmp(a, "--mem")) && i + 1 < argc) budget = parse_size(argv[++i]);
        else if (!strcmp(a, "--coarse") && i + 1 < argc) coarse = atoll(argv[++i]);
        else if (!strcmp(a, "--tau") && i + 1 < argc) tau = atoll(argv[++i]);
        else if (!strcmp(a, "--timings")) g_timings = 1;
        else if (!strcmp(a, "--stats")) stats = 1;
        else if (a[0] == '-' && a[1]) usage();
        else if (nin < 4096) ins[nin++] = a;
    }
    if (!selp || !outp || nin == 0) usage();
    if (threads < 1) threads = 1;
    omp_set_num_threads(threads);
    g_t0 = g_tl = now();
    if (!budget) budget = mem_available() / 2;

    Sel S;
    load_selection(selp, &S);
    const int K = S.K;

    /* ---- reserve one virtual region for all inputs; plain files are mmap'ed into it in place */
    Input *IN = xcalloc(nin, sizeof(Input));
    size_t total_cap = 0, est_text = 0;
    for (int i = 0; i < nin; i++) {
        struct stat st;
        if (stat(ins[i], &st) != 0) { fprintf(stderr, "karyosort-c: input not found: %s\n", ins[i]); return 1; }
        IN[i].path = ins[i];
        IN[i].fsize = (size_t)st.st_size;
        IN[i].gz = is_gz(ins[i]) == 1;
        size_t est = IN[i].gz ? gz_estimate(ins[i], IN[i].fsize) : IN[i].fsize;
        /* reservation: virtual only (MAP_NORESERVE), so be generous for gzip */
        size_t c = IN[i].gz ? (est > 32 * IN[i].fsize ? est : 32 * IN[i].fsize) + (1 << 20) : IN[i].fsize + 1;
        size_t pg = (size_t)sysconf(_SC_PAGESIZE);
        c = (c + pg - 1) / pg * pg + pg;
        IN[i].cap = c;
        IN[i].base = total_cap;
        total_cap += c;
        est_text += est;
    }
    if (est_text > budget) {
        fprintf(stderr, "karyosort-c: input text (~%.2f GB) exceeds the memory budget (%.2f GB); use karyosort.py (external mode)\n",
                est_text / 1e9, budget / 1e9);
        return EXIT_FALLBACK;
    }
    if (total_cap > OFF_MAX) die("inputs too large for 40-bit offsets");
    u8 *base = mmap(NULL, total_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (base == MAP_FAILED) die("cannot reserve address space");

    int err = 0;
#pragma omp parallel for schedule(dynamic, 1) num_threads(nin < threads ? nin : threads)
    for (int i = 0; i < nin; i++) {
        Input *I = &IN[i];
        u8 *dst = base + I->base;
        if (I->gz) {
            size_t n = gunzip_into(I->path, I->fsize, dst, I->cap - 1);
            if (n == (size_t)-1) { err = 1; continue; }
            I->len = n;
        } else if (I->fsize > 0) {
            int fd = open(I->path, O_RDONLY);
            u8 last = '\n';
            if (fd < 0 || pread(fd, &last, 1, (off_t)I->fsize - 1) != 1) { err = 2; if (fd >= 0) close(fd); continue; }
            if (last == '\n') {  /* map the file itself at its slot: zero copy */
                void *m = mmap(dst, I->fsize, PROT_READ, MAP_PRIVATE | MAP_FIXED, fd, 0);
                if (m == MAP_FAILED) err = 2;
                madvise(dst, I->fsize, MADV_WILLNEED);
            } else {             /* no final newline: copy and append one */
                size_t o = 0;
                while (o < I->fsize) {
                    ssize_t r = pread(fd, dst + o, I->fsize - o, (off_t)o);
                    if (r <= 0) { err = 2; break; }
                    o += (size_t)r;
                }
            }
            close(fd);
            I->len = I->fsize;
        }
        if (I->len > 0 && dst[I->len - 1] != '\n') dst[I->len++] = '\n';
    }
    if (err == 1) die("gzip output larger than the reserved size");
    if (err == 2) die("cannot read input");
    size_t S_bytes = 0;
    for (int i = 0; i < nin; i++) S_bytes += IN[i].len;
    lap("read+decompress");

    /* ---- chunks: ~4 per thread, aligned to line starts, in input order */
    int maxch = 4 * threads * nin + nin;
    i64 *cb = xmalloc(sizeof(i64) * maxch), *ce = xmalloc(sizeof(i64) * maxch);
    int C = 0;
    size_t target = S_bytes / (4 * (size_t)threads) + 1;
    if (target < (1 << 20)) target = 1 << 20;
    for (int i = 0; i < nin; i++) {
        size_t a = IN[i].base, z = IN[i].base + IN[i].len;
        while (a < z) {
            size_t e = a + target;
            if (e >= z || C + 1 >= maxch) e = z;
            else {
                const u8 *nl = memchr(base + e, '\n', z - e);
                e = nl ? (size_t)(nl - base) + 1 : z;
            }
            cb[C] = (i64)a;
            ce[C] = (i64)e;
            C++;
            a = e;
        }
    }
    /* ---- count lines per chunk */
    i64 *nl = xcalloc(C + 1, sizeof(i64));
#pragma omp parallel for schedule(dynamic, 1)
    for (int c = 0; c < C; c++) {
        const u8 *p = base + cb[c], *e = base + ce[c];
        i64 n = 0;
        while (p < e) {
            const u8 *q = memchr(p, '\n', (size_t)(e - p));
            if (!q) break;
            n++;
            p = q + 1;
        }
        nl[c] = n;
    }
    i64 *lstart = xcalloc(C + 1, sizeof(i64));
    for (int c = 0; c < C; c++) lstart[c + 1] = lstart[c] + nl[c];
    i64 L = lstart[C];
    {
        double need = (double)S_bytes + 32.0 * L + (256 << 20);
        if (need > (double)budget) {
            fprintf(stderr, "karyosort-c: estimated need %.2f GB exceeds the memory budget %.2f GB; use karyosort.py (external mode)\n",
                    need / 1e9, budget / 1e9);
            return EXIT_FALLBACK;
        }
    }

    /* ---- parse: key/value per line; per-chunk n_c and max start */
    u64 *keys = xmalloc(sizeof(u64) * (L ? L : 1)), *vals = xmalloc(sizeof(u64) * (L ? L : 1));
    i64 *cnt = xcalloc((size_t)C * K + 1, sizeof(i64)), *mxs = xcalloc((size_t)C * K + 1, sizeof(i64));
    i64 nbad = 0;
#pragma omp parallel for schedule(dynamic, 1) reduction(+ : nbad)
    for (int c = 0; c < C; c++) {
        const u8 *buf = base;
        i64 p = cb[c], end = ce[c], i = lstart[c];
        i64 *ccnt = cnt + (size_t)c * K, *cmx = mxs + (size_t)c * K;
        while (p < end) {
            i64 ls = p;
            u64 h = 0;
            while (buf[p] != '\t' && buf[p] != '\n') { h = h * 31 + buf[p]; p++; }
            i64 clen = p - ls;
            int rank = -1;
            if (buf[p] == '\t') {
                int j = (int)(h & S.mask);
                while (S.trank[j] >= 0) {
                    if (S.th[j] == h && S.tlen[j] == clen && memcmp(S.blob + S.toff[j], buf + ls, (size_t)clen) == 0) {
                        rank = S.trank[j];
                        break;
                    }
                    j = (j + 1) & S.mask;
                }
            }
            u64 key = SENT;
            if (rank >= 0) {
                p++;
                u64 s = 0, e = 0;
                int nd = 0;
                while (buf[p] >= '0' && buf[p] <= '9') { s = s * 10 + (buf[p] - '0'); p++; nd++; }
                int good = nd > 0 && nd <= 11 && buf[p] == '\t';
                if (good) {
                    p++;
                    nd = 0;
                    while (buf[p] >= '0' && buf[p] <= '9') { e = e * 10 + (buf[p] - '0'); p++; nd++; }
                    u8 ch = buf[p];
                    good = nd > 0 && nd <= 11 && (ch == '\t' || ch == '\n' || ch == '\r');
                }
                if (!good || e < s || s > START_MAX || e - s > LEN_MAX) {
                    nbad++;
                } else {
                    key = (u64)rank << 56 | s << 20 | (e - s);
                    ccnt[rank]++;
                    if ((i64)s > cmx[rank]) cmx[rank] = (i64)s;
                }
            }
            const u8 *q = memchr(buf + p, '\n', (size_t)(end - p));
            p = (q ? (i64)(q - buf) : end - 1) + 1;
            u64 ll = (u64)(p - ls);
            if (ll > LINE_MAX_LEN) { nbad++; key = SENT; }
            keys[i] = key;
            vals[i] = (u64)ls << 24 | ll;
            i++;
        }
    }
    if (nbad) {
        fprintf(stderr, "karyosort-c: fast path not applicable (%lld malformed / out-of-budget lines); use fallback\n", (long long)nbad);
        return EXIT_FALLBACK;
    }
    lap("count+parse");

    /* ---- bucket plan (karyotype prior, count-weighted) */
    i64 n_c[MAXK] = {0}, M_c[MAXK] = {0};
    for (int c = 0; c < C; c++)
        for (int r = 0; r < K; r++) {
            n_c[r] += cnt[(size_t)c * K + r];
            if (mxs[(size_t)c * K + r] > M_c[r]) M_c[r] = mxs[(size_t)c * K + r];
        }
    i64 N = 0;
    for (int r = 0; r < K; r++) N += n_c[r];
    i64 Bc = N / (coarse > 0 ? coarse : 1);
    if (Bc < 1) Bc = 1;
    i64 cB[MAXK], cbase[MAXK + 1];
    double f[MAXK];
    cbase[0] = 0;
    for (int r = 0; r < K; r++) {
        if (n_c[r] > 0) {
            double x = (double)Bc * (double)n_c[r] / (double)(N > 0 ? N : 1);
            i64 b = (i64)nearbyint(x);
            cB[r] = b < 1 ? 1 : b;
        } else cB[r] = 0;
        f[r] = (double)cB[r] / ((double)M_c[r] + 1.0);
        cbase[r + 1] = cbase[r] + cB[r];
    }
    i64 B = cbase[K] > 0 ? cbase[K] : 1;

    /* ---- histogram per chunk, prefix sums (bucket-major, chunk-minor => stable), scatter */
    i64 *hist = xcalloc((size_t)C * B, sizeof(i64));
#define BUCKET(k) ({ u64 _k = (k); int _r = (int)(_k >> 56); i64 _s = (i64)((_k >> 20) & START_MAX); \
                     i64 _b = (i64)((double)_s * f[_r]); if (_b >= cB[_r]) _b = cB[_r] - 1; cbase[_r] + _b; })
#pragma omp parallel for schedule(dynamic, 1)
    for (int c = 0; c < C; c++) {
        i64 *h = hist + (size_t)c * B;
        for (i64 i = lstart[c]; i < lstart[c + 1]; i++)
            if (keys[i] != SENT) h[BUCKET(keys[i])]++;
    }
    i64 *bstart = xcalloc(B + 1, sizeof(i64)), *btot = xcalloc(B, sizeof(i64));
    for (i64 b = 0; b < B; b++) {
        i64 acc = bstart[b];
        for (int c = 0; c < C; c++) {
            i64 x = hist[(size_t)c * B + b];
            hist[(size_t)c * B + b] = acc;  /* becomes the destination cursor */
            acc += x;
        }
        btot[b] = acc - bstart[b];
        bstart[b + 1] = acc;
    }
    u64 *ok = xmalloc(sizeof(u64) * (N ? N : 1)), *ov = xmalloc(sizeof(u64) * (N ? N : 1));
#pragma omp parallel for schedule(dynamic, 1)
    for (int c = 0; c < C; c++) {
        i64 *d = hist + (size_t)c * B;
        for (i64 i = lstart[c]; i < lstart[c + 1]; i++) {
            u64 k = keys[i];
            if (k == SENT) continue;
            i64 j = d[BUCKET(k)]++;
            ok[j] = k;
            ov[j] = vals[i];
        }
    }
    free(keys);
    free(vals);
    free(hist);
    lap("bucket+scatter");

    /* ---- sort every bucket */
    i64 maxb = 0;
    for (i64 b = 0; b < B; b++) if (btot[b] > maxb) maxb = btot[b];
#pragma omp parallel
    {
        u64 *sk = xmalloc(sizeof(u64) * (maxb ? maxb : 1)), *sv = xmalloc(sizeof(u64) * (maxb ? maxb : 1));
#pragma omp for schedule(dynamic, 16)
        for (i64 b = 0; b < B; b++) {
            i64 n = btot[b];
            if (n <= 1) continue;
            if (n <= tau) insertion(ok, ov, bstart[b], bstart[b] + n);
            else radix(ok, ov, bstart[b], bstart[b] + n, sk, sv);
        }
        free(sk);
        free(sv);
    }
    free(ok);
    lap("sort");

    /* ---- output: byte offsets per bucket */
    i64 *obyte = xcalloc(B + 1, sizeof(i64));
#pragma omp parallel for schedule(dynamic, 16)
    for (i64 b = 0; b < B; b++) {
        i64 s = 0;
        for (i64 i = bstart[b]; i < bstart[b] + btot[b]; i++) s += (i64)(ov[i] & LINE_MAX_LEN);
        obyte[b + 1] = s;
    }
    for (i64 b = 0; b < B; b++) obyte[b + 1] += obyte[b];
    int fd = open(outp, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) die("cannot open output");
    /* Parallel gather, SEQUENTIAL write: parts of ~2 MB are gathered by all threads into a window
     * of ~128 MB, while a single writer thread streams the previous window to disk in file order
     * (double buffering).  Scattered parallel pwrites were 5-10x slower once the output exceeds
     * the page cache (random I/O on the WSL2 virtual disk). */
    const i64 part = 2 << 20, window = 128 << 20;
    i64 *pb = xmalloc(sizeof(i64) * (B + 2));
    int P = 0;
    pb[P++] = 0;
    for (i64 b = 1; b < B; b++)
        if (obyte[b] - obyte[pb[P - 1]] >= part) pb[P++] = b;
    pb[P] = B;
    int *wq = xmalloc(sizeof(int) * (P + 2)), W = 0;
    wq[W++] = 0;
    for (int q = 1; q < P; q++)
        if (obyte[pb[q]] - obyte[pb[wq[W - 1]]] >= window) wq[W++] = q;
    wq[W] = P;
    size_t wcap = 1;
    for (int w = 0; w < W; w++) {
        size_t n = (size_t)(obyte[pb[wq[w + 1]]] - obyte[pb[wq[w]]]);
        if (n > wcap) wcap = n;
    }
    u8 *wbuf[2] = {xmalloc(wcap), xmalloc(wcap)};
    WriteJob job[2];
    pthread_t th;
    int running = 0, werr = 0;
    const int flush_early = (size_t)obyte[B] > mem_available() / 4;
    for (int w = 0; w < W; w++) {
        u8 *buf = wbuf[w & 1];
        i64 off0 = obyte[pb[wq[w]]];
        size_t n = (size_t)(obyte[pb[wq[w + 1]]] - off0);
#pragma omp parallel for schedule(dynamic, 1)
        for (int q = wq[w]; q < wq[w + 1]; q++) {
            u8 *dst = buf + (obyte[pb[q]] - off0);
            size_t o = 0;
            for (i64 i = bstart[pb[q]]; i < bstart[pb[q + 1]]; i++) {
                u64 v = ov[i];
                size_t ln = (size_t)(v & LINE_MAX_LEN);
                memcpy(dst + o, base + (v >> 24), ln);
                o += ln;
            }
        }
        if (running) {
            pthread_join(th, NULL);
            werr |= job[(w - 1) & 1].err;
            running = 0;
        }
        if (n) {
            job[w & 1] = (WriteJob){fd, buf, n, (off_t)off0, 0, flush_early};
            if (pthread_create(&th, NULL, write_job, &job[w & 1]) != 0) die("cannot start writer thread");
            running = 1;
        }
    }
    if (running) {
        pthread_join(th, NULL);
        werr |= job[(W - 1) & 1].err;
    }
    free(wbuf[0]);
    free(wbuf[1]);
    if (werr || close(fd) != 0) die("write failed");
    lap("gather+write");

    if (g_timings) fprintf(stderr, "  %-20s %8.3f s\n", "TOTAL (in-process)", now() - g_t0);
    if (stats) {
        double q = 1.0 / (double)B, chi = 0;
        for (i64 b = 0; b < B; b++) {
            double p = (double)btot[b] / (double)(N ? N : 1);
            chi += (p - q) * (p - q) / q;
        }
        fprintf(stderr, "  stats: N=%lld buckets=%lld chi2=%.4f max_bucket=%lld lines=%lld text=%zu\n",
                (long long)N, (long long)B, chi, (long long)maxb, (long long)L, S_bytes);
    }
    printf("%s\n", outp);
    return 0;
}
