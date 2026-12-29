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


def compare(program, abi, accepted, fragment=None):
    p = subprocess.run([sys.argv[1], "check", "--abi", abi, "-"],
                       input=program, capture_output=True, text=True)
    if p.returncode != (0 if accepted else 1) or (not accepted and "-:" not in p.stderr):
        raise SystemExit(f"{abi} expected acceptance={accepted}\n{program}{p.stdout}{p.stderr}")
    if not accepted and fragment and fragment not in p.stderr:
        raise SystemExit(f"{abi} expected diagnostic fragment {fragment!r}\n{program}{p.stdout}{p.stderr}")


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


JOIN_FACTS = [
    "lost", "zero", "u8", "u16", "u32", "u64",
    "(ro u8 ptr)", "(mut u8 ptr)", "(ro u32 ptr)", "(mut u32 ptr)",
    "(io uart ptr)", "(original s0)", "(clobbered callee)",
]
UNUSABLE = ("lost", "(clobbered callee)")
VALUE_TYPES = {
    "u8": "u8", "u16": "u16", "u32": "u32", "u64": "u64",
    "(ro u8 ptr)": "*u8", "(mut u8 ptr)": "*mut u8",
    "(ro u32 ptr)": "*u32", "(mut u32 ptr)": "*mut u32",
}


def parse_terms(text):
    tokens, cur, depth = [], [], 0
    for ch in text:
        if ch == "(":
            depth += 1
            cur.append(ch)
        elif ch == ")":
            depth -= 1
            cur.append(ch)
        elif ch.isspace() and depth == 0:
            if cur:
                tokens.append("".join(cur))
                cur = []
        else:
            cur.append(ch)
    if cur:
        tokens.append("".join(cur))
    return tokens


def join_setup(fact, reg):
    if fact == "lost":
        return []
    if fact == "zero":
        return ["  addi t1 <- zero, 0"]
    if fact in VALUE_TYPES:
        return [f"  addi t1 <- {reg}, 0"]
    if fact == "(io uart ptr)":
        return ["  pseudo mmio t1 <- &port"]
    if fact == "(original s0)":
        return ["  addi t1 <- s0, 0"]
    if fact == "(clobbered callee)":
        return ["  pseudo call callee"]
    raise SystemExit(f"unknown join fact: {fact}")


def join_probe(lhs, rhs, ret, tail):
    """Join lhs with rhs, then run tail. The checker follows the fall-through
    path first and stops at the first bad use, so a fact that cannot be used
    alone goes on the branch. Otherwise the probe would fail before the join."""
    arg0 = VALUE_TYPES.get(lhs, "u64")
    arg1 = VALUE_TYPES.get(rhs, "u64")
    first, second = join_setup(lhs, "a0"), join_setup(rhs, "a1")
    if lhs in UNUSABLE:
        first, second = second, first
    lines = [
        "registers Port = { data: u8 @0 ro }",
        "device port : Port = 0x10000000",
        "section text",
        "extern callee : none -> none",
        f"probe : {arg0}, {arg1} -> {ret}",
        "probe =",
        "  addi sp <- sp, -16",
        "  sd 8[sp] <- ra",
        "  beq s1, zero, .second",
        *first,
        "  jal zero, .join",
        ".second:",
        *second,
        ".join:",
        *tail,
        "  ld ra <- 8[sp]",
        "  addi sp <- sp, 16",
        "  pseudo ret",
    ]
    return "\n".join(lines) + "\n"


def compare_join(program, accepted, fragment=None):
    p = subprocess.run([sys.argv[1], "check", "--abi", "lp64", "-"],
                       input=program, capture_output=True, text=True)
    ok = p.returncode == (0 if accepted else 1)
    if not accepted and fragment and fragment not in p.stderr:
        ok = False
    if not ok:
        raise SystemExit(f"lp64 join expected acceptance={accepted} fragment={fragment!r}\n"
                         f"{program}{p.stdout}{p.stderr}")


def differential_joins(tmp, source):
    queries = tmp / "join_queries.srs"
    rules = source[:source.index("init =")]
    total = 0
    for lhs in JOIN_FACTS:
        batch = " ".join(f"({lhs} {rhs} join)" for rhs in JOIN_FACTS)
        queries.write_text(rules + f"init = begin. begin --> [{batch}] batch. [query]\n")
        output = sol("run", queries)
        if not output.startswith("[") or not output.endswith("] batch"):
            raise SystemExit(output)
        results = parse_terms(output.removeprefix("[").removesuffix("] batch"))
        if len(results) != len(JOIN_FACTS):
            raise SystemExit(f"Expected {len(JOIN_FACTS)} join results, got {results}")
        for rhs, verdict in zip(JOIN_FACTS, results):
            if verdict == "lost":
                # Two unusable facts are refused on the first path already.
                # Only then may the message name the call instead of the join.
                early = lhs in UNUSABLE and rhs == "(clobbered callee)"
                frag = "clobbered" if early else "unavailable"
                compare_join(join_probe(lhs, rhs, "none", ["  addi t2 <- t1, 0"]), False, frag)
            elif verdict == "(clobbered callee)":
                compare_join(join_probe(lhs, rhs, "none", ["  addi t2 <- t1, 0"]), False, "clobbered")
            elif verdict == "(original s0)":
                compare_join(join_probe(lhs, rhs, "none", ["  addi s0 <- zero, 0", "  addi s0 <- t1, 0"]), True)
                compare_join(join_probe(lhs, rhs, "none", ["  addi t2 <- t1, 1"]), False, "opaque")
            elif verdict == "zero":
                compare_join(join_probe(lhs, rhs, "u8", ["  addi a0 <- t1, 0"]), True)
                compare_join(join_probe(lhs, rhs, "u64", ["  addi a0 <- t1, 0"]), True)
            elif verdict in VALUE_TYPES:
                ty = VALUE_TYPES[verdict]
                compare_join(join_probe(lhs, rhs, ty, ["  addi a0 <- t1, 0"]), True)
                wrong = "*mut " + ty[1:] if ty.startswith("*") and not ty.startswith("*mut ") else ("u64" if ty == "u8" else "u8")
                # A setup failure must not count as the expected type rejection.
                frag = ("Ptr Mutable" if wrong.startswith("*mut ")
                        else "UInt U64" if wrong == "u64" else "UInt U8")
                compare_join(join_probe(lhs, rhs, wrong, ["  addi a0 <- t1, 0"]), False, frag)
            elif verdict == "(io uart ptr)":
                compare_join(join_probe(lhs, rhs, "u8", ["  mmio lbu a0 <- Port.data[t1]"]), True)
                compare_join(join_probe(lhs, rhs, "u8", ["  lbu a0 <- Port.data[t1]"]), False,
                             "explicit mmio")
            else:
                raise SystemExit(f"unexpected join verdict: {verdict}")
            total += 1
    print(f"{total} join pairs matched")


def check_entries():
    # Mirror the plans in entries.srs. Only a typed result and complete
    # restoration of the caller's state satisfy this particular contract.
    for typed, ra, saved, free, mask in itertools.product([False, True], repeat=5):
        result = "(a0 : u64)" if typed else "()"
        lines = ["extension zicsr", "section text", "extern leaf : entry () -> " + result,
                 "export probe : entry () -> (a0 : u64)", "probe:",
                 "addi sp <- sp, -16", "sd 8[sp] <- ra", "sd 0[sp] <- s0",
                 "addi s0 <- zero, 1", "pseudo call leaf"]
        if ra:
            lines.append("ld ra <- 8[sp]")
        if saved:
            lines.append("ld s0 <- 0[sp]")
        if free:
            lines.append("addi sp <- sp, 16")
        lines.append("pseudo irq_save t2")
        if mask:
            lines.append("pseudo irq_restore t2")
        accepted = all([typed, ra, saved, free, mask])
        # Check the first diagnostic the verifier reports. A setup failure
        # would otherwise look like the expected rejection.
        fragment = None if accepted else (
            "interrupt state" if not mask else
            "unbalanced" if not free else
            "restore ra" if not ra else
            "restore s0" if not saved else
            "clobbered")
        compare("\n".join(lines + ["pseudo ret", ""]), "lp64", accepted, fragment)
    print("32 entry and return plans matched")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 test/type_models.py PATH_TO_PHANTASM")
    verify("entries.srs", 127, "entryTerminates exactReturnContract")
    check_entries()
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
        differential_joins(tmp, (MODELS / "joins.srs").read_text())
