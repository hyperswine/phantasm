"""Optional. The standalone build and RV64 fixture never invoke FP-RISC."""
import os
from pathlib import Path
import sys
from rv64 import ROOT, GNU, run, versions, assemble, execute

PIN = "80c0797a38277f198588d87455f677ec729b3d59"
OUT = ROOT / "build/interop"


def main(binary, checkout):
    versions()
    OUT.mkdir(parents=True, exist_ok=True)
    if run("git", "-C", checkout, "rev-parse", "HEAD").decode().strip() != PIN:
        sys.exit("Expected FP-RISC checkout at " + PIN)
    src = ROOT / "test/interop"
    env = dict(os.environ, FPR_HOME=str(checkout), FPR_PATH=str(checkout),
               XDG_CACHE_HOME=str(OUT/"cache"))
    run(checkout/"fpr", "compile", "--system=bare-metal", "--target=rv64",
        "--profile=builtin", "--raw", "--lib", "--export=triple:triple,productPlus:product_plus",
        src/"word.fpr", OUT/"word.s", env=env)
    assert (OUT/"word.s.abirev").read_text().strip() == "321"
    asm = (OUT/"word.s").read_text()
    assert "call fpr_fn__x24arc_x2eI64mul" in asm
    assert "(KWord KWord -> KWord)" in asm and "(KWord -> KWord)" in asm
    (OUT/"bridge.s").write_bytes(run(binary,"emit","--abi","fpr-raw-321",src/"bridge.ph"))
    assemble(OUT/"bridge.s", OUT/"bridge.o")
    assemble(OUT/"word.s", OUT/"word.o")
    assemble(ROOT/"test/rv64/interop.s", OUT/"boot.o")
    ld = OUT/"interop.ld"
    ld.write_text("ENTRY(_start)\nSECTIONS { .text 0x80000000 : { *(.text.boot) *(.text .text.*) } }\n")
    elf = OUT/"interop.elf"
    run(GNU+"ld", "--no-relax", "--gc-sections", "-T", ld,
        OUT/"boot.o", OUT/"bridge.o", OUT/"word.o", "-o", elf)
    dump = run(GNU+"objdump","-d","-M","no-aliases",elf)
    (OUT/"interop.txt").write_bytes(dump)
    assert b"<fpr_fn__x24arc_x2eI64mul>" in dump and b"<triple>" in dump
    execute(elf, b"")
    print("FP-RISC raw 321: both directions passed, including high bits, overflow, sp/s0/s1")


if __name__ == "__main__":
    main(*[Path(p).resolve() for p in sys.argv[1:]])
