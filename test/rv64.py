"""Verify the unlinked object, both signed-low placements and actual RV64 execution."""
from pathlib import Path
import re
import subprocess as sp
import sys

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build" / "rv64"
GNU = "riscv64-unknown-elf-"
EXPECTED = b"hello, world!"


def run(*args, **kw):
    return sp.run(args, check=True, stdout=sp.PIPE, timeout=15, **kw).stdout


def versions():
    for tool in ("as", "ld", "objdump", "objcopy", "nm"):
        line = run(GNU + tool, "--version").splitlines()[0]
        if not line.endswith(b" 2.43.1"):
            sys.exit(f"expected binutils 2.43.1, found {line!r}")
    if not run("qemu-system-riscv64", "--version").startswith(b"QEMU emulator version 11.2.0"):
        sys.exit("expected QEMU 11.2.0")


def assemble(source, target, arch="rv64i"):
    run(GNU+"as", "-march="+arch, "-mabi=lp64", "-mno-relax", source, "-o", target)


def execute(elf, expected):
    actual = run("qemu-system-riscv64", "-machine", "virt", "-m", "32M", "-bios", "none",
                 "-display", "none", "-serial", "stdio", "-monitor", "none", "-kernel", elf)
    assert actual == expected, actual


def storage(binary):
    source = OUT / "storage.ph"
    source.write_text("""section data
one : u8
one = 7
word : u64
word = 0x8877665544332211
tail : u32
tail = 0xaabbccdd
section bss
scratch : array 16 u8
scratch = reserve
""")
    listing = run(binary, "listing", "--abi", "lp64", source)
    assert b".data+0x8 word  size=8 align=8 padding=7" in listing
    assert b".bss+0x0 scratch  size=16" in listing
    (OUT/"storage.s").write_bytes(run(binary, "emit", "--abi", "lp64", source))
    assemble(OUT/"storage.s", OUT/"storage.o")
    run(GNU+"objcopy", "-O", "binary", "-j", ".data", OUT/"storage.o", OUT/"data")
    assert (OUT/"data").read_bytes() == bytes.fromhex("07 00000000000000 1122334455667788 ddccbbaa")
    sections = run(GNU+"objdump", "-h", OUT/"storage.o").decode()
    assert re.search(r"\.bss\s+0*10\s", sections)
    print("Verified scalar byte order, padding, data and zero-fill size")


def main(binary):
    versions()
    OUT.mkdir(exist_ok=True, parents=True)
    storage(binary)
    example = ROOT / "examples/hello.ph"
    # Check the literal intent example unchanged. Export its entry only
    # in the harness so a separate boot object can link to it.
    run(binary, "check", "--abi", "lp64", example)
    src = OUT / "hello.ph"
    src.write_text(example.read_text().replace("myroutine :", "export myroutine :"))
    for mode, ext in [("emit", "s"), ("listing", "lst")]:
        (OUT / ("hello."+ext)).write_bytes(run(binary, mode, "--abi", "lp64", src))
    assemble(OUT/"hello.s", OUT/"hello.o")
    assemble(ROOT/"test/rv64/boot.s", OUT/"boot.o")
    obj = run(GNU+"objdump", "-dr", "-M", "no-aliases", OUT/"hello.o").decode()
    (OUT/"object.txt").write_text(obj)
    assert re.search(r"c:\s+R_RISCV_PCREL_HI20\s+mystr\b", obj)
    anchor = re.search(r"^0+c <(\.Lhi_\d+)>:", obj, re.M)[1]
    assert re.search(r"10:\s+R_RISCV_PCREL_LO12_I\s+"+re.escape(anchor)+r"\s", obj)
    assert re.search(r"1c:\s+R_RISCV_CALL_PLT\s+print_byte", obj)
    assert "R_RISCV_RELAX" not in obj
    assert len(re.findall(r"^\s*[a-f0-9]+:\s+[a-f0-9]{8}\s", obj, re.M)) == 15
    run(GNU+"objcopy", "-O", "binary", "-j", ".rodata", OUT/"hello.o", OUT/"bytes")
    assert (OUT/"bytes").read_bytes() == EXPECTED + b"\0"
    for delta, hi, lo in [(0x7ff, 0, 2047), (0x800, 1, -2048)]:
        prefix = OUT / f"plus-{delta:x}"
        ld, elf = prefix.with_suffix(".ld"), prefix.with_suffix(".elf")
        ld.write_text(f"""ENTRY(_start)
SECTIONS {{
  .boot 0x80000000 : {{ *(.text.boot) }}
  .text 0x80000200 : {{ *(.text) }}
  .rodata 0x{0x8000020c+delta:x} : {{ *(.rodata) }}
}}
""")
        run(GNU+"ld", "--no-relax", "-T", ld, OUT/"boot.o", OUT/"hello.o", "-o", elf)
        dump = run(GNU+"objdump", "-d", "-M", "no-aliases", elf).decode()
        prefix.with_suffix(".txt").write_text(dump)
        syms = {s[2]: int(s[0],16) for s in (l.split() for l in run(GNU+"nm", elf).decode().splitlines()) if len(s)==3}
        assert syms["mystr"] - (syms["myroutine"]+12) == delta
        assert re.search(rf"8000020c:.*auipc\s+s0,0x{hi}\b", dump)
        assert re.search(rf"80000210:.*addi\s+s0,s0,{lo}\b", dump)
        execute(elf, EXPECTED)
        print(f"+{delta:#x}: high {hi}, low {lo}, exact 13-byte output, preserved stack and s0/s1")


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
