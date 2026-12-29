"""Check finite Sol models, then compare the memory rules with Phantasm."""
import itertools
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

MODELS = Path(__file__).resolve().parents[1] / "models"


def sol(action, path, *args, status=0):
    p = subprocess.run([os.getenv("FPR", "fpr"), "srs", action, path, *args],
                       text=True, capture_output=True)
    if p.returncode != status:
        raise SystemExit(f"{path}: exit {p.returncode}\n{p.stdout}{p.stderr}")
    return p.stdout.strip()


def verify(name, size, properties):
    for engine in ("vm", "ref"):
        output = sol("check", MODELS / name, "--engine", engine, "--timeout-ms", "60000")
        expected = [f"{size} states, {size-1} edges"]
        expected.extend("VERIFIED " + prop for prop in properties.split())
        if output.splitlines() != expected:
            raise SystemExit(f"Unexpected {engine} result for {name}\n{output}")
        print(name, engine, output, sep="\n")


def probe(region, permission, width, space, op, result):
    if region == "io":
        header = (f"registers Port = {{ data: {width} @0 {permission} }}\n"
                  "device port : Port = 0x10000000\n")
        args, setup, address, src = "u32", "  pseudo mmio t0 <- &port\n", "Port.data[t0]", "a0"
    else:
        ptr = "*mut " if region == "mut" else "*"
        header, args, setup, address, src = "", ptr + width + ", u32", "", "0[a0]", "a1"
    marker = "mmio " if space == "mmio" else ""
    operands = f"a0 <- {address}" if op.startswith("l") else f"{address} <- {src}"
    return (f"{header}section text\nprobe : {args} -> {result}\nprobe =\n"
            f"{setup}  {marker}{op} {operands}\n  pseudo ret\n")


def compare(program, abi, accepted):
    p = subprocess.run([sys.argv[1], "check", "--abi", abi, "-"],
                       input=program, capture_output=True, text=True)
    if p.returncode != (0 if accepted else 1) or (not accepted and "-:" not in p.stderr):
        raise SystemExit(f"{abi} expected acceptance={accepted}\n{program}{p.stdout}{p.stderr}")


def differential(tmp, source):
    regions = [("ro", "rw"), ("mut", "rw"), ("io", "ro"), ("io", "wo"), ("io", "rw")]
    ops = "lb lbu lh lhu lw lwu ld sb sh sw sd".split()
    queries = tmp / "queries.srs"
    rules = source[:source.index("init =")]
    total = accepted = loads = 0
    for (arch, abi), (region, perm), width, space in itertools.product(
            [("u32", "ilp32"), ("u64", "lp64")], regions, "u8 u16 u32 u64".split(), ["memory", "mmio"]):
        batch = " ".join(f"({arch} ({region} {width} {perm} ptr) {space} {op} access)" for op in ops)
        queries.write_text(rules + f"init = begin. begin --> [{batch}] batch. [query]\n")
        output = sol("run", queries)
        results = output.removeprefix("[").removesuffix("] batch").split()
        if not output.startswith("[") or not output.endswith("] batch") or len(results) != len(ops):
            raise SystemExit(output)
        for op, verdict in zip(ops, results):
            args = region, perm, width, space, op
            result = "none" if verdict in ("reject", "unchanged") else verdict
            compare(probe(*args, result), abi, verdict != "reject")
            total += 1
            accepted += verdict != "reject"
            if result != "none":
                compare(probe(*args, "u32" if result == "u8" else "u8"), abi, False)
                loads += 1
    print(f"{total} accesses matched ({accepted} accepted), {loads} wrong load types rejected")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 test/type_models.py PATH_TO_PHANTASM")
    verify("joins.srs", 2380, "completeTriple noInventedFact predecessorOrder grouping idempotent greatestCommonFact")
    verify("access.srs", 1895, "reachesVerdict permissionsAndSpace widthAndArchitecture loadResultAndStoreEffect legalOperationsAccepted")
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        shutil.copy(MODELS / "facts.srs", tmp)
        source = (MODELS / "access.srs").read_text()
        mutant = tmp / "broken.srs"
        mutant.write_text(source.replace("ro write regionAllows = false.", "ro write regionAllows = true."))
        trace = sol("check", mutant, status=1)
        if "VIOLATED permissionsAndSpace" not in trace:
            raise SystemExit(trace)
        print("Detected illegal read-only store in mutant")
        differential(tmp, source)
