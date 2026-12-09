#!/usr/bin/env python3
"""Drop files from the Linux page cache without root: fsync, then posix_fadvise(DONTNEED).

Used by the benchmark harness between runs so that WSL2's page cache (which counts against the
Windows host's memory) stays small.  Directories are walked recursively.
Usage: evict.py PATH [PATH...]
"""
import os
import sys


def evict(path: str) -> int:
    n = 0
    if os.path.isdir(path):
        for root, _dirs, files in os.walk(path):
            for f in files:
                n += evict(os.path.join(root, f))
        return n
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError:
        return 0
    try:
        try:
            os.fsync(fd)  # dirty pages cannot be dropped until written back
        except OSError:
            pass
        os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
        n = 1
    finally:
        os.close(fd)
    return n


if __name__ == "__main__":
    print(sum(evict(p) for p in sys.argv[1:]), "files evicted", file=sys.stderr)
