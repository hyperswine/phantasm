# Phantasm type rules in Sol

These finite models follow [Check.hs](../src/Phantasm/Check.hs) and
[Layout.hs](../src/Phantasm/Layout.hs). Equations compute type judgments.
Transitions enumerate inputs. Each model checks that every path reaches
a complete input or verdict, then checks invariants on those states.
[Shared equations](facts.srs) define equality and the finite fact domain.

## Control-flow joins

[joins.srs](joins.srs) models one register or stack slot in `joinState`
after the stack depths and interrupt masks agree. The 13 facts include
absence, zero, four integer widths, representative read-only, mutable and
device pointers, a saved register and a call clobber.

`A B supports` means that knowing A justifies B. Every fact supports
itself and absence. Zero also supports every unsigned integer width.
For example, joining zero with u32 keeps u32. Joining zero with a pointer
loses the pointer.

Across all 2,197 ordered triples, the result must be justified by both
predecessors and must support every fact common to them. Changing the
order, regrouping merges or repeating an input must preserve the result.
These checks concern the merge algebra. They assume the incoming facts
are valid and do not check the worklist algorithm.

## Loads and stores

[access.srs](access.srs) checks 880 combinations of two machine widths,
five pointer capabilities, four cell widths, two access markers and eleven
opcodes. The checker decodes each instruction. A separate policy table
specifies which capabilities permit each direction, the required width,
RV64 restrictions and the expected result. Every permitted operation must
succeed. Successful loads must yield the specified register type and
stores must produce no register result.

Assume a valid base, aligned offset zero, a known field for device
accesses, an integer store source and a writable load destination.
This excludes stack accesses, address bounds, aliasing and runtime values.
The checks establish properties of these finite models. They do not prove
the Haskell implementation sound for arbitrary programs.

## Entry and return contracts

[entries.srs](entries.srs) explores 32 RV64 epilogues. A routine saves
`ra` and `s0`, changes `s0`, calls a leaf and promises a u64 result.
The choices are a typed or void callee, whether to reload each register,
release the frame and restore the interrupt mask. Every path must reach
a verdict and exactly the fully restored, typed plan should pass. The test
driver independently builds each plan as Phantasm source. This model
assumes a valid prologue and covers one call and one saved register.

## Reproduce

Use an FP-RISC checkout with Sol SRS and the Spot backend built. From the
Phantasm root with the two repositories side by side, run

```sh
export FPR="$PWD/../fprisc/fpr"
export SRS_SPOT="$PWD/../fprisc/build/srs-spot"
"$FPR" srs check models/entries.srs
"$FPR" srs check models/joins.srs
"$FPR" srs check models/access.srs
cabal build exe:phantasm
python3 test/type_models.py "$(cabal list-bin exe:phantasm)"
```

The [test driver](../test/type_models.py) checks property names and graph
sizes with the VM and reference engines. It temporarily enables writes
through read-only pointers and requires a counterexample to
`permissionsAndSpace`. One witness is an RV32 `sb` through a read-only
u8 pointer. It also runs the Sol equations on every access and compares
each verdict with a generated Phantasm program. For each successful load
it tries an incorrect return type too. This comparison checks acceptance
and rejection, including rejection during layout validation on RV32.
It does not compare diagnostic reasons.

The driver also runs the Sol `join` equation on every ordered pair of the
13-fact model domain, 169 pairs in all. That domain is absence, zero, four
integer widths, representative pointers, one saved register and one call
clobber. It is not every fact the checker can hold. For each pair it generates an RV64 program that brings the facts to
a join on two paths, then uses the register as the joined fact allows and,
for most facts, in a way it forbids. A lost fact must be reported as
unavailable. The checker follows one path first and stops at the first bad
use, so a lost or clobbered fact goes on the second path. When both facts
are unusable, the first path already fails. Those four pairs check only
the rejection.
