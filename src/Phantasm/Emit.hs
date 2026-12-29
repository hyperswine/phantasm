module Phantasm.Emit (render, View(..)) where

import Phantasm.Layout
import Phantasm.Effects (summaries, totals)
import Data.List (intercalate, mapAccumL)
import qualified Data.Map.Strict as M
import Text.Printf (printf)
import Phantasm.Syntax

contract :: Sig -> String
contract (Sig args out) = "entry " ++ bindings args ++ " -> " ++ bindings (maybe [] pure out)
  where
    bindings ts = "(" ++ intercalate ", " [r ++ " : " ++ ty t | (r,t) <- zip argumentRegs ts] ++ ")"
    ty (UInt w) = mnemonic w
    ty (Ptr region shapeTy) = (if region == Mutable then "*mut " else "*") ++
      case shapeTy of { Cell w -> mnemonic w; Record n -> n }

data View = Assembly | Listing deriving Eq

-- Without relaxation, section offsets and instruction counts are exact.
-- Link-time absolute addresses belong to the disassembler, not this listing.
render :: View -> Env -> [Decl] -> String
render view env decls = unlines (header ++ concat groups ++ choose [] (totals decls))
  where
    abi = profile env
    arch = if native abi == U32 then "RV32I" else "RV64I"
    suffix = if csr env then "_Zicsr" else ""
    ps = plans env
    header = case view of
      Assembly -> [".option norvc", ".option norelax"]
      Listing -> [arch ++ suffix ++ "  little-endian  no compression  no relaxation  " ++ show abi]
    (_,groups) = mapAccumL emit M.empty decls
    choose asm listing = if view == Assembly then asm else listing
    emit offsets (Zicsr _) = (offsets,[])
    emit offsets (Layout _ kind typ fs) =
      let t = ps M.! typ
          io = kind == RegisterLayout
          tag = case kind of
            StructLayout -> "struct"
            RegisterLayout -> "registers"
            ExplicitLayout -> "layout"
          heading = printf "%s %s size=%d align=%d" (tag :: String)
                        typ (bytes t) (alignment t)
          item end (Pad l k) = (end+k,"  pad " ++ show k ++ " at +" ++ show end ++ " line " ++ show l)
          item _ (Placed l n w pos) =
            (pos + width w, "  " ++ typ ++ "." ++ n ++ " +" ++ show pos ++ " " ++ show w ++ " line " ++ show l)
          item end (Field n w _ perm) =
            let pos = position (fields t M.! n)
            in (pos + width w,printf "  %s.%s +%d %s padding=%d%s" typ n pos (show w)
                (pos-end) (if io then " " ++ show perm else ""))
          (stop,rows) = mapAccumL item 0 fs
      in (offsets,choose [] (heading : rows ++ ["  tail padding=" ++ show (bytes t-stop)]))
    emit offsets (Device _ n typ addr) =
      (offsets,choose [] [printf "device %s : %s @0x%x" n typ addr])
    emit offsets (Extern l n sig) = (offsets,choose [".extern " ++ n] ["extern " ++ n ++ " : " ++ contract sig ++ " line " ++ show l])
    emit offsets (Object _ area n size w val) =
      let sec = case area of RO -> ".rodata"; RW -> ".data"; BSS -> ".bss"
          start = M.findWithDefault 0 sec offsets
          (stride,align) = dimensions ps w
          pad = (-start) `mod` align
          count = size * stride
          pc = start + pad
          initData = case val of
            Bytes bs -> ".byte " ++ intercalate ", " (map show bs)
            Scalar v | w == Cell U8 -> ".byte " ++ show v
            Scalar v -> "." ++ show align ++ "byte " ++ show v
            Reserve -> ".zero " ++ show count
          asm = [".section " ++ sec,".balign " ++ show align,".type " ++ n ++ ", @object",
                 n ++ ":", "  " ++ initData, ".size " ++ n ++ ", " ++ show count]
          layout = [printf "%s+0x%x %s  size=%d align=%d padding=%d  %s" sec pc n count align pad initData]
      in (M.insert sec (pc+count) offsets, choose asm layout)
    emit offsets (Routine l pub n sig body) =
      let start = M.findWithDefault 0 ".text" offsets
          pcs = scanl (+) start (map (opSize . snd) body)
          heading = [".text",".balign 4"] ++ [".globl " ++ n | pub /= Local] ++ [".type " ++ n ++ ", @function", n ++ ":"]
          heading' = [printf ".text+0x%x %s:" start n, "  " ++ show pub ++ " " ++ n ++ " : " ++ contract sig ++ " line " ++ show l]
          rows = concat (zipWith (emitOp l) pcs body)
          footer = [".size " ++ n ++ ", .-" ++ n]
      in (M.insert ".text" (last pcs) offsets, choose heading (heading' ++ summaries env body) ++ rows ++ choose footer [])
    emitOp routine pc (line,op) =
      let local label = ".Lph_" ++ anchorId routine ++ "_" ++ label
          at :: Int -> String -> String
          at delta text = printf "  %04x  line %-4s %s" (pc + delta) (show line) text
          ins text = choose ["  " ++ text] [at 0 text]
          offset (At n) = n
          offset (Member typ f) = position (fields (ps M.! typ) M.! f)
          mem k r off base = ins (k ++ " " ++ r ++ ", " ++ show (offset off) ++ "(" ++ base ++ ")")
          pair a b = choose ["  " ++ a,"  " ++ b] [at 0 a,at 4 b]
          triple k a b c = ins (k ++ " " ++ a ++ ", " ++ b ++ ", " ++ c)
      in case op of
        Label label -> [local label ++ ":" ++ case (view,line) of
          (Listing,Source _ (_:_)) -> "  # " ++ show line
          _ -> ""]
        Immediate k d r v -> triple (mnemonic k) d r (show v)
        Binary k d a b -> triple (mnemonic k) d a b
        Lui d v -> ins ("lui " ++ d ++ ", " ++ show v)
        ReadMem _ k r off base -> mem (mnemonic k) r off base
        WriteMem _ k off base r -> mem (mnemonic k) r off base
        Fence -> ins "fence iorw, iorw"
        Branch k a b label -> triple (mnemonic k) a b (local label)
        DeviceBase r n -> case symbols env M.! n of
          PeripheralBase _ addr ->
            let hi = (addr + 2048) `div` 4096
                lo = addr - hi * 4096
            in pair ("lui " ++ r ++ ", " ++ show hi) ("addi " ++ r ++ ", " ++ r ++ ", " ++ show lo)
          _ -> error "unchecked device base"
        Mask r -> pair ("csrrci " ++ r ++ ", mstatus, 8") ("andi " ++ r ++ ", " ++ r ++ ", 8")
        Restore r -> ins ("csrrs zero, mstatus, " ++ r)
        ReadCSR d n -> ins ("csrrs " ++ d ++ ", " ++ n ++ ", zero")
        WritePC r -> ins ("csrrw zero, mepc, " ++ r)
        Mret -> ins "mret"
        Jump label -> ins ("jal zero, " ++ local label)
        Address r symbolName ->
          let anchor = ".Lhi_" ++ anchorId line
              hi = "auipc " ++ r ++ ", %pcrel_hi(" ++ symbolName ++ ")"
              lo = "addi " ++ r ++ ", " ++ r ++ ", %pcrel_lo(" ++ anchor ++ ")"
          in (anchor ++ ":") : choose ["  " ++ hi, "  " ++ lo]
               [at 0 (hi ++ "  R_RISCV_PCREL_HI20"),at 4 (lo ++ "  R_RISCV_PCREL_LO12_I")]
        Call symbolName -> choose ["  call " ++ symbolName]
          [at 0 ("auipc ra, 0  R_RISCV_CALL_PLT " ++ symbolName),at 4 "jalr ra, 0(ra)"]
        Ret -> ins "jalr zero, 0(ra)"
