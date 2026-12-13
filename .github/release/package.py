"""Rebuild the Mac installation ZIP using only tracked blobs from a release tag."""
from datetime import datetime, timezone
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess
import sys
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED


def git(*args):
    return subprocess.check_output(["git", *args])


def package(tag, output):
    version = re.fullmatch(r"v([0-9]+\.[0-9]+)\.([0-9]+)", tag)
    if not version:
        raise ValueError("Expected vMAJOR.MINOR.PATCH")
    suffix = version[1] if version[2] == "0" else tag[1:]
    root = f"TizzyQ-Dot-{suffix}"
    commit = git("rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}").decode().strip()
    if tag == "v3.6.0" and commit != "059e93bb2ded1b2ddcb8c088d0aaf33a72462dfd":
        raise ValueError("Unexpected 3.6 source commit")
    files = {}
    for entry in git("ls-tree", "-r", "-z", commit).split(b"\0"):
        if not entry:
            continue
        header, name = entry.decode().split("\t", 1)
        mode, kind, oid = header.split()
        if name.startswith(".github/"):
            continue
        if kind != "blob" or mode not in ("100644", "100755"):
            raise ValueError(f"Unsupported file type for {name}")
        files[name] = (int(mode, 8), oid)

    # Git omits file times. Preserve the original 3.6 ZIP metadata so the
    # pre-existing download and GitHub release have exactly the same hash.
    times_file = Path(__file__).with_name(f"{tag}.json")
    times = json.loads(times_file.read_text()) if times_file.exists() else {}
    if times_file.exists() and set(times) != set(files):
        raise ValueError("File list differs from release manifest")
    stamp = int(git("show", "-s", "--format=%ct", commit))
    default = datetime.fromtimestamp(stamp, timezone.utc)
    archive = output / (root + ".zip")
    with ZipFile(archive, "x", compression=ZIP_DEFLATED, compresslevel=6) as z:
        for name, (mode, oid) in sorted(files.items()):
            written = datetime.fromisoformat(times[name]) if name in times else default
            item = ZipInfo(f"{root}/{name}", written.timetuple()[:6])
            item.create_system = 3
            item.external_attr = mode << 16
            z.writestr(item, git("cat-file", "blob", oid), compress_type=ZIP_DEFLATED, compresslevel=6)
    with ZipFile(archive) as z:
        if z.testzip() is not None:
            raise ValueError("ZIP verification failed")
    print(f"{sha256(archive.read_bytes()).hexdigest()}  {archive.name}")


if __name__ == "__main__":
    package(sys.argv[1], Path(sys.argv[2]))
