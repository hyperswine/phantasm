"""Standalone machine tests. Pass a QOS checkout for the real console driver."""
import json
from pathlib import Path
import re
import sys

from rv64 import GNU, ROOT, EXPECTED, run, versions

HERE = ROOT / "test/firmware"
QOS_REV = "ab517015af763788ea11533a744ae7fe01880346"


def instruction_matrix(ph, bits):
    """Check emitted opcodes against binutils, including all shift boundaries."""
    abi = "ilp32" if bits == 32 else "lp64"
    out = ROOT / "build" / f"matrix{bits}"
    out.mkdir(exist_ok=True, parents=True)
    source = ["section text", "matrix : none -> none", "matrix ="]
    expected = []

    def add(op, operands):
        source.append(op + " " + operands)
        expected.append(op)

    add("lui", "t0 <- 0xabcde")
    add("addi", "t1 <- zero, -9")
    for op in "add sub xor or and sll srl sra slt sltu".split():
        add(op, "t2 <- t0, t1")
    for op in "andi ori xori slti sltiu".split():
        add(op, "t2 <- t0, -2048")
    for op in "slli srli srai".split():
        add(op, f"t2 <- t0, {bits-1}")
    if bits == 64:
        for op in "addw subw sllw srlw sraw".split():
            add(op, "t2 <- t0, t1")
        for op in "addiw slliw srliw sraiw".split():
            add(op, "t2 <- t0, 31")
    for op in "beq bne blt bge bltu bgeu".split():
        add(op, "t0, t1, .end")
    source.extend([".end:", "pseudo ret"])
    expected.append("jalr")
    src = out / "matrix.ph"
    src.write_text("\n".join(source) + "\n")
    asm, obj = out / "matrix.s", out / "matrix.o"
    asm.write_bytes(run(ph, "emit", "--abi", abi, src))
    run(GNU+"as", f"-march=rv{bits}i", "-mabi="+abi, "-mno-relax", asm, "-o", obj)
    dump = run(GNU+"objdump", "-d", "-M", "no-aliases", obj).decode()
    actual = re.findall(r"^\s*[a-f0-9]+:\s+[a-f0-9]{8}\s+(\w+)", dump, re.M)
    assert actual == expected, (actual, expected)
    print(f"RV{bits}I: {len(actual)} arithmetic, branch and return opcodes matched disassembly")


def macro_matrix(ph, bits):
    """Repeated expansions must assemble with private labels and HI/LO pairs."""
    abi = "ilp32" if bits == 32 else "lp64"
    out = ROOT / "build" / f"matrix{bits}"
    src = out / "macros.ph"
    src.write_text("""section rodata
byte : u8
byte = 1
spin : macro Reg
spin 'r =
  pseudo lla 'r <- &byte
  1:
    beq zero, zero, 2f
    jal zero, 1b
  2:
twice : macro Reg
twice 'r =
  spin 'r
  spin 'r
section text
make_probe : macro Ident
make_probe 'symbol =
  export 'symbol : entry () -> ()
  'symbol:
  twice t0
  pseudo ret
make_probe probe
""")
    asm, obj = out/"macros.s", out/"macros.o"
    data = run(ph, "emit", "--abi", abi, src)
    assert data == run(ph, "emit", "--abi", abi, src)
    asm.write_bytes(data)
    run(GNU+"as", f"-march=rv{bits}i", "-mabi="+abi, "-mno-relax", asm, "-o", obj)
    assert len(section(obj, ".text")) == 36
    run(GNU+"ld", "-m", f"elf{bits}lriscv", "--no-relax", "-e", "probe",
        "-Ttext=0x10000", obj, "-o", out/"macros.elf")
    print(f"RV{bits}I: deterministic nested labels and paired relocations linked")


def link_and_run(ph, example, boot, arch, expected, objects=()):
    bits = arch[2:4]
    abi = "ilp32" if bits == "32" else "lp64"
    out = ROOT / "build" / example
    out.mkdir(exist_ok=True, parents=True)
    src = ROOT / "examples" / (example + ".ph")
    for mode, ext in [("emit", "s"), ("listing", "lst")]:
        (out / ("checked." + ext)).write_bytes(run(ph, mode, "--abi", abi, src))
    for source, obj in [(boot, "boot.o"), (out/"checked.s", "checked.o")]:
        run(GNU+"as", "-march="+arch, "-mabi="+abi, "-mno-relax", source, "-o", out/obj)
    elf = out / "virt.elf"
    run(GNU+"ld", "-m", "elf"+bits+"lriscv", "--no-relax", "-T", HERE/"virt.ld",
        out/"boot.o", out/"checked.o", *objects, "-o", elf)
    dump = run(GNU+"objdump", "-d", "-M", "no-aliases", elf).decode()
    (out/"linked.txt").write_text(dump)
    assert "elf"+bits+"-littleriscv" in dump
    actual = run("qemu-system-riscv"+bits, "-machine", "virt", "-m", "32M", "-bios", "none",
                 "-display", "none", "-serial", "stdio", "-monitor", "none", "-kernel", elf)
    assert actual == expected, actual
    return dump


def section(path, name):
    target = path.with_name(path.name + name + ".bin")
    run(GNU+"objcopy", "-O", "binary", "-j", name, path, target)
    return target.read_bytes()


def compare_uart(ph):
    """Keep the handwritten callbacks as an independent expansion oracle."""
    out = ROOT / "build/qos-virt"
    out.mkdir(exist_ok=True, parents=True)
    for tag, src in [("original", HERE/"qos-virt-original.ph"),
                     ("macros", ROOT/"examples/qos-virt.ph")]:
        assembly = out / (tag + ".s")
        assembly.write_bytes(run(ph, "emit", "--abi", "lp64", src))
        run(GNU+"as", "-march=rv64i", "-mabi=lp64", "-mno-relax",
            assembly, "-o", out/(tag+".o"))
    for name in [".text", ".rodata"]:
        original = section(out/"original.o", name)
        assert original and original == section(out/"macros.o", name), name
    print("UART object .text and .rodata match the handwritten fixture")


def qos_console(ph, qos):
    revision = run("git", "-C", qos, "rev-parse", "HEAD").decode().strip()
    if revision != QOS_REV:
        sys.exit(f"expected QOS {QOS_REV}, found {revision}")
    paths = ["bsp/virt/board.json", "hal/drivers/uart16550.c",
             "hal/drivers/uart16550.h", "hal/classes/console.h"]
    run("git", "-C", qos, "diff", "--exit-code", "HEAD", "--", *paths)
    devices = json.loads((qos / paths[0]).read_text())["devices"]
    uart, = [d for d in devices if d["name"] == "con0" and d["driver"] == "uart16550"]
    base = int(uart["params"]["base"], 0)
    assert base == int(uart["base"], 0) == 0x10000000
    out = ROOT / "build/qos-virt"
    out.mkdir(exist_ok=True, parents=True)
    objs = []
    for src in [qos / paths[1], HERE/"qos.c"]:
        obj = out / (src.stem+".o")
        run(GNU+"gcc", "-std=c11", "-ffreestanding", "-O2", "-march=rv64i", "-mabi=lp64",
            "-mno-relax", "-mcmodel=medany", "-msmall-data-limit=0", "-I", qos,
            "-DCON0="+hex(base), "-c", src, "-o", obj)
        objs.append(obj)
    dump = link_and_run(ph, "qos-virt", HERE/"qos.s", "rv64i", b"Phantasm -> QOS\n", objs)
    # Compare after relocation too. Identical unlinked bytes alone would
    # miss a reference to the wrong symbol.
    run(GNU+"ld", "-m", "elf64lriscv", "--no-relax", "-T", HERE/"virt.ld",
        out/"boot.o", out/"original.o", *objs, "-o", out/"original.elf")
    for name in [".text", ".rodata"]:
        original = section(out/"original.elf", name)
        assert original and original == section(out/"virt.elf", name), name
    print("UART linked .text and .rodata match the handwritten fixture")
    for func in ["uart_read", "uart_write", "greet", "u_open", "u_write", "console_write"]:
        assert f"<{func}>:" in dump
    print(f"QOS {revision[:12]} virt: driver and Phantasm callbacks, exact 16-byte UART output")


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) not in (2, 3):
        sys.exit("usage: python3 test/firmware.py PHANTASM [QOS_CHECKOUT] (assertions required)")
    ph = Path(sys.argv[1]).resolve()
    versions()
    for bits in (32, 64):
        instruction_matrix(ph, bits)
        macro_matrix(ph, bits)
    dump = link_and_run(ph, "hello32", ROOT/"test/rv64/boot.s", "rv32i", EXPECTED)
    assert re.search(r"sw\s+ra,4\(sp\)", dump)
    print("RV32I: ILP32 call, stack and exact hello output")
    dump = link_and_run(ph, "virt-trap", HERE/"traps.s", "rv64i_zicsr", b"!")
    assert "mret" in dump and "csrrci" in dump and "csrrs" in dump
    print("RV64I: ECALL, hart 0 software IRQ, register and MIE restoration, padded struct counters")
    compare_uart(ph)
    if len(sys.argv) == 3:
        qos_console(ph, Path(sys.argv[2]).resolve())
