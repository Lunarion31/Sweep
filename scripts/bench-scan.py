#!/usr/bin/env python3
"""Benchmark `sweep scan` and check that two builds report the same thing.

  scripts/bench-scan.py OLD NEW [--where warm,cold,home] [--runs 7] [--keep DIR]

OLD and NEW are `sweep` binaries; pass the same one twice to see the noise. Runs alternate.
  warm  a generated home folder in the temp folder, read once before timing
  cold  the same tree on a disk image that is remounted before every run, which needs no sudo
  home  your real home folder, read-only (sweep scan changes nothing)

--keep DIR leaves the generated trees in DIR for the next run. Exits 1 if the builds disagree.
Other programs write to a real home folder during the runs, so there a difference counts only
when every round shows it.
"""
import argparse, collections, ctypes, json, mmap, os, shutil, statistics, subprocess, sys, tempfile, time
from multiprocessing import Pool

OLD_DATE = time.time() - 90 * 86400
MS_INVALIDATE = 2

libc = ctypes.CDLL(None, use_errno=True)
libc.mmap.restype = ctypes.c_void_p
libc.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_longlong]
libc.msync.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int]
libc.host_statistics.argtypes = [ctypes.c_uint, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p]
libc.munmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t]


def tree(job):
    """Writes `files` small files under `root`, `fan` folders per level, nested `depth` deep."""
    root, files, fan, depth, seed = job
    folders = []
    level = [root]
    for _ in range(depth):
        level = [f"{d}/d{i}" for d in level[:fan] for i in range(fan)]
        folders += level
    for d in folders:
        os.makedirs(d, exist_ok=True)
    for i in range(files):
        with open(f"{folders[i % len(folders)]}/f{i}.js", "wb") as f:
            f.write(b"x" * ((i * 37 + seed * 101) % 9000))
    return files


def put(path, data=b"{}"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def build_fixture(home):
    h = lambda rel: os.path.join(home, rel)
    jobs = [(h(f"Library/Caches/zz.fixture.app{i}"), 25000 if i == 0 else 400, 4, 4, i) for i in range(30)]
    jobs += [(h(f"Library/Logs/zz-log{i}"), 100, 2, 2, i) for i in range(10)]
    jobs += [(h(f"Library/Developer/Xcode/DerivedData/App{i}"), 2500, 5, 5, i) for i in range(4)]
    jobs += [(h(".npm/_cacache"), 12000, 16, 2, 1), (h(".cache/uv"), 12000, 6, 5, 2), (h(".ollama/models"), 20, 1, 1, 3)]
    for i in range(12):
        project = h(f"code/group{i % 3}/web{i}")
        put(project + "/package.json")
        jobs += [(f"{project}/node_modules/pkg{p}", 60, 3, 2, p) for p in range(60)]
        jobs += [(f"{project}/src", 400, 4, 3, i)]
    for name, manifest, folder in [("rust", "Cargo.toml", "target"), ("swift", "Package.swift", ".build"), ("next", "package.json", ".next")]:
        put(h(f"code/{name}/{manifest}"))
        jobs.append((h(f"code/{name}/{folder}"), 5000, 5, 4, 7))
    put(h("code/py/.venv/pyvenv.cfg"))
    jobs.append((h("code/py/.venv/lib"), 6000, 6, 4, 9))
    with Pool(8) as pool:
        files = sum(pool.imap_unordered(tree, jobs, chunksize=8))
    put(h("Downloads/Old.dmg"), b"x" * 300_000)
    put(h("Downloads/keep.txt"))
    os.makedirs(h("Library/Application Support/Sweep"), exist_ok=True)
    # Sweep drops the /private prefix from paths, so its list must not have it either.
    never = [h(rel).removeprefix("/private") for rel in ["Library/Caches/zz.fixture.app3", "code/group0/web0/node_modules/pkg1"]]
    put(h("Library/Application Support/Sweep/never-touch.json"), json.dumps(never).encode())
    # A file 80 folders down, hard links inside one item and between two, and links that lead out.
    deep = h("Library/Caches/zz.fixture.deep") + "/n" * 80
    put(deep + "/bottom", b"x" * 20_000)
    os.makedirs(h("Library/Caches/zz.fixture.links"))
    for i in range(5000):
        source = h(f"Library/Caches/zz.fixture.links/f{i}")
        put(source, b"x" * 5000)
        os.link(source, h(f"Library/Caches/zz.fixture.app{4 + i % 3}/link{i}"))
        os.link(source, h(f"Library/Caches/zz.fixture.links/again{i}"))
    os.symlink(h("Downloads"), h("Library/Caches/zz.fixture.app5/downloads"))
    os.symlink(h("Library/Caches"), h("Library/Caches/zz.fixture.loop"))
    os.symlink("/nowhere", h("Library/Caches/zz.fixture.app5/broken"))
    for i in range(12):
        os.utime(h(f"code/group{i % 3}/web{i}/node_modules"), (OLD_DATE, OLD_DATE))
    for rel in ["code/rust/target", "code/swift/.build", "code/next/.next", "code/py/.venv"]:
        os.utime(h(rel), (OLD_DATE, OLD_DATE))
    os.makedirs(h("Library/Developer/Xcode/Archives/secret"))
    for rel in ["Library/Caches/zz.fixture.app6/d0", "Library/Developer/Xcode/Archives"]:
        os.chmod(h(rel), 0)
    return files + 15000


def make_fixture(home):
    start = time.perf_counter()
    files = build_fixture(home)
    print(f"fixture: {files} files in {time.perf_counter() - start:.0f} s", flush=True)


class Image:
    def __init__(self, folder):
        self.file, self.mount = folder + "/home.sparseimage", folder + "/mount"
        os.makedirs(self.mount, exist_ok=True)
        if os.path.exists(self.file):
            self.attach()
            return
        run("hdiutil", "create", "-size", "8g", "-type", "SPARSE", "-fs", "APFS", "-volname", "SweepBench", self.file)
        self.attach()
        make_fixture(self.mount)

    def attach(self):
        run("hdiutil", "attach", self.file, "-mountpoint", self.mount, "-nobrowse", "-owners", "on", "-noverify")

    def detach(self):
        for attempt in range(20):
            if subprocess.run(["hdiutil", "detach", self.mount], capture_output=True).returncode == 0:
                return
            time.sleep(0.5)
        run("hdiutil", "detach", "-force", self.mount)

    def drop_cache(self):
        """Unmounting drops the volume's own cache; msync drops the image file's pages too."""
        self.detach()
        size = os.path.getsize(self.file)
        with open(self.file, "rb") as f:
            page = libc.mmap(None, size, mmap.PROT_READ, mmap.MAP_SHARED, f.fileno(), 0)
            if page == ctypes.c_void_p(-1).value or libc.msync(page, size, MS_INVALIDATE) != 0:
                raise OSError(ctypes.get_errno(), "could not drop the image from the file cache")
            libc.munmap(page, size)
        self.attach()


def run(*cmd):
    subprocess.run(cmd, check=True, capture_output=True)


def cpu_seconds():
    """CPU time used by every program since startup."""
    ticks = (ctypes.c_uint * 4)()  # user, system, idle, nice
    if libc.host_statistics(libc.mach_host_self(), 3, ticks, ctypes.byref(ctypes.c_uint(4))) != 0:
        raise OSError("could not read the CPU load")
    return (ticks[0] + ticks[1] + ticks[3]) / 100


def undisturbed(measure, limit=4.0, seconds=1500):
    """Runs `measure` again until other programs used fewer than `limit` cores before and during it."""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        before = cpu_seconds()
        time.sleep(0.5)
        if (cpu_seconds() - before) / 0.5 < limit:
            before = cpu_seconds()
            result = measure()
            others = (cpu_seconds() - before - result[1]) / result[0]
            if others < limit:
                return (*result, others)
        time.sleep(1)
    sys.exit(f"Other programs kept the CPU busy for {seconds} s. Try again later.")


def scan(binary, home):
    env = dict(os.environ, **({"CFFIXED_USER_HOME": home} if home else {}))
    with tempfile.TemporaryFile() as out:
        start = time.perf_counter()
        child = subprocess.Popen([binary, "scan", "--all", "--items", "--json"], stdout=out, env=env)
        _, status, usage = os.wait4(child.pid, 0)
        seconds = time.perf_counter() - start
        if status != 0:
            sys.exit(f"{binary} failed with status {status}")
        out.seek(0)
        report = json.load(out)
    for c in report:
        if c["bytes"] != sum(i["bytes"] for i in c["items"]):
            sys.exit(f"{binary} reports {c['bytes']} bytes for {c['id']}, which is not what its items add up to")
    return seconds, usage.ru_utime + usage.ru_stime, usage.ru_maxrss / 1e6, report


def signature(report):
    """Everything the scan decides, with items sorted by path: the order of equal sizes isn't promised."""
    return {c["id"]: (c["safety"], c["noAccess"], c["bytes"], sorted((i["path"], i["bytes"]) for i in c["items"])) for c in report}


def differences(a, b):
    out = []
    for id in sorted(a.keys() | b.keys()):
        x, y = a.get(id), b.get(id)
        if x == y:
            continue
        old, new = collections.defaultdict(list), collections.defaultdict(list)
        for items, category in ((old, x), (new, y)):
            for path, size in category[3] if category else []:
                items[path].append(size)
        changed = [f"{id}: {p}: {old[p]} against {new[p]}" for p in sorted(old.keys() | new.keys()) if old[p] != new[p]]
        out += changed or [f"{id}: category: {x and x[:3]} against {y and y[:3]}"]
        if x and y and x[:2] != y[:2]:
            out.append(f"{id}: safety and access: {x[:2]} against {y[:2]}")
    return out


def bench(name, binaries, home, runs, before=lambda: None, shared=False):
    samples = {side: [] for side in binaries}
    disagreements = []
    for i in range(runs):
        reports = {}
        for side in list(binaries)[::1 if i % 2 == 0 else -1]:
            seconds, cpu, peak, report, others = undisturbed(lambda: before() or scan(binaries[side], home))
            samples[side].append((seconds, cpu, peak, others))
            reports[side] = signature(report)
        disagreements.append(differences(reports["old"], reports["new"]))
    items = sum(len(c[3]) for c in reports["new"].values())
    total = sum(c[2] for c in reports["new"].values())
    print(f"\n{name}: {runs} runs each, {items} items, {total:,} bytes")
    medians = {}
    for side, rows in samples.items():
        wall, cpu, rss, others = zip(*rows)
        medians[side] = statistics.median(wall)
        print(f"  {side}  median {medians[side]:.3f} s  range {min(wall):.3f}-{max(wall):.3f}  cpu {statistics.median(cpu):.2f} s  peak {statistics.median(rss):.1f} MB  other programs {max(others):.1f} cores at most")
    print(f"  time {100 * (medians['new'] / medians['old'] - 1):+.1f}%  results differ in {sum(map(bool, disagreements))} of {runs} rounds")
    if shared:
        always = set.intersection(*({line.rsplit(": ", 1)[0] for line in found} for found in disagreements))
        disagreements = [[line for line in found if line.rsplit(": ", 1)[0] in always] for found in disagreements]
        print(f"  {len(always)} differences seen in every round")
    for line in max(disagreements, key=len)[:10]:
        print("    " + line)
    return not any(disagreements)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("old")
    parser.add_argument("new")
    parser.add_argument("--where", default="warm,cold,home")
    parser.add_argument("--runs", type=int, default=7)
    parser.add_argument("--keep", metavar="DIR", help="folder for the generated trees, reused if they exist")
    args = parser.parse_args()
    binaries = {"old": os.path.abspath(args.old), "new": os.path.abspath(args.new)}
    where = args.where.split(",")
    same = True
    folder = os.path.abspath(args.keep) if args.keep else tempfile.mkdtemp(prefix="sweep-bench-")
    try:
        if "warm" in where:
            home = folder + "/home"
            if not os.path.exists(home):
                make_fixture(home)
            scan(binaries["old"], home)
            same &= bench("fixture, warm", binaries, home, args.runs)
        if "cold" in where:
            image = Image(folder)
            try:
                same &= bench("fixture, cold", binaries, image.mount, args.runs, image.drop_cache)
            finally:
                image.detach()
    finally:
        if not args.keep:
            subprocess.run(["chmod", "-R", "u+rwx", folder], capture_output=True)
            shutil.rmtree(folder)
    if "home" in where:
        scan(binaries["old"], None)
        same &= bench("home folder, warm", binaries, None, args.runs, shared=True)
    sys.exit(0 if same else 1)


if __name__ == "__main__":
    main()
