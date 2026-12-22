module Phantasm.Emit (render, View(..)) where

import Data.Char (toLower)
import Data.List (intercalate, mapAccumL)
import qualified Data.Map.Strict as M
import Text.Printf (printf)
import Phantasm.Syntax

data View = Assembly | Listing deriving Eq

-- Without relaxation, section offsets and instruction counts are exact.
-- Link-time absolute addresses belong to the disassembler, not this listing.
render :: View -> ABI -> [Decl] -> String
render view abi decls = unlines (header ++ concat groups)
  where
    header = case view of
      Assembly -> [".option norvc", ".option norelax"]
      Listing -> ["RV64I  little-endian  no compression  no relaxation  " ++ show abi]
    (_,groups) = mapAccumL emit M.empty decls
    choose asm listing = if view == Assembly then asm else listing
    emit offsets (Extern _ n _) = (offsets,[".extern " ++ n])
    emit offsets (Object _ area n size w val) =
      let sec = case area of RO -> ".rodata"; RW -> ".data"; BSS -> ".bss"
          start = M.findWithDefault 0 sec offsets
          align = width w
          pad = (-start) `mod` align
          count = size * align
          pc = start + pad
          initData = case val of
            Bytes bs -> ".byte " ++ intercalate ", " (map show bs)
            Scalar v | w == U8 -> ".byte " ++ show v
            Scalar v -> "." ++ show align ++ "byte " ++ show v
            Reserve -> ".zero " ++ show count
          asm = [".section " ++ sec,".balign " ++ show align,".type " ++ n ++ ", @object",
                 n ++ ":", "  " ++ initData, ".size " ++ n ++ ", " ++ show count]
          layout = [printf "%s+0x%x %s  size=%d align=%d padding=%d  %s" sec pc n count align pad initData]
      in (M.insert sec (pc+count) offsets, choose asm layout)
    emit offsets (Routine l pub n _ body) =
      let start = M.findWithDefault 0 ".text" offsets
          pcs = scanl (+) start (map (opSize . snd) body)
          heading = [".text"] ++ [".globl " ++ n | pub] ++ [".type " ++ n ++ ", @function", n ++ ":"]
          heading' = [printf ".text+0x%x %s:" start n]
          rows = concat (zipWith (emitOp l) pcs body)
          footer = [".size " ++ n ++ ", .-" ++ n]
      in (M.insert ".text" (last pcs) offsets, choose heading heading' ++ rows ++ choose footer [])
    emitOp routine pc (line,op) =
      let local label = ".Lph_" ++ show routine ++ "_" ++ label
          at :: Int -> String -> String
          at offset text = printf "  %04x  line %-4d %s" (pc + offset) line text
          ins text = choose ["  " ++ text] [at 0 text]
          mem k r off base = ins (k ++ " " ++ r ++ ", " ++ show off ++ "(" ++ base ++ ")")
      in case op of
        Label label -> [local label ++ ":"]
        Addi d r k -> ins ("addi " ++ d ++ ", " ++ r ++ ", " ++ show k)
        Add d a b -> ins ("add " ++ d ++ ", " ++ a ++ ", " ++ b)
        BitOp k d a v -> ins (map toLower (show k) ++ " " ++ d ++ ", " ++ a ++ ", " ++ show v)
        ReadMem k r off base -> mem (map toLower (show k)) r off base
        Save off r -> mem "sd" r off "sp"
        Beq a b label -> ins ("beq " ++ a ++ ", " ++ b ++ ", " ++ local label)
        Jump label -> ins ("jal zero, " ++ local label)
        Address r symbolName ->
          let anchor = ".Lhi_" ++ show line
              hi = "auipc " ++ r ++ ", %pcrel_hi(" ++ symbolName ++ ")"
              lo = "addi " ++ r ++ ", " ++ r ++ ", %pcrel_lo(" ++ anchor ++ ")"
          in (anchor ++ ":") : choose ["  " ++ hi, "  " ++ lo]
               [at 0 (hi ++ "  R_RISCV_PCREL_HI20"),at 4 (lo ++ "  R_RISCV_PCREL_LO12_I")]
        Call symbolName -> choose ["  call " ++ symbolName]
          [at 0 ("auipc ra, 0  R_RISCV_CALL_PLT " ++ symbolName),at 4 "jalr ra, 0(ra)"]
        Ret -> ins "jalr zero, 0(ra)"
