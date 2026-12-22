module Main (main) where

import Control.Monad (forM_)
import Data.List (isInfixOf)
import Phantasm
import System.Exit (die)

routine :: String -> [String] -> String
routine sig ops = unlines (["section text", "f : " ++ sig, "f ="] ++ ops)

plain :: [String] -> String
plain = routine "none -> none"

withCall :: [String] -> String
withCall ops = unlines (["section text", "extern clobber : none -> none",
  "f : none -> none", "f =", "addi sp <- sp, -16", "sd 8[sp] <- ra"] ++ ops ++
  ["ld ra <- 8[sp]", "addi sp <- sp, 16", "pseudo ret"])

expect :: Bool -> String -> String -> IO ()
expect success fragment src = case compile LP64 Listing "test.ph" src of
  Left e | not success && isInfixOf fragment e -> pure ()
         | otherwise -> die (src ++ "\nunexpected error: " ++ e ++ "\nexpected " ++ fragment)
  Right listing | success && isInfixOf fragment listing -> pure ()
                | otherwise -> die (src ++ "\nunexpected acceptance or missing listing: " ++ fragment)

main :: IO ()
main = do
  hello <- readFile "examples/hello.ph"
  let ret = "pseudo ret"
      call = "pseudo call clobber"
      saved = ["sd 0[sp] <- s1","addi s1 <- zero, 9",call,"addi t2 <- s1, 1","ld s1 <- 0[sp]"]
      loop = ["addi t0 <- zero, 1",".again:","beq t0, zero, .out",call,"jal zero, .again",".out:"]
      loadArg op = unlines ["section text", "extern accept : u32 -> u64", "f : *u32 -> u64",
                "f =", "addi sp <- sp, -16", "sd 8[sp] <- ra", op ++ " a0 <- 0[a0]",
                "pseudo call accept", "ld ra <- 8[sp]", "addi sp <- sp, 16", ret]
      good =
        [ ("R_RISCV_CALL_PLT",withCall ["addi t0 <- zero, 1",call,"addi t0 <- zero, 1",".loop:","beq t0, zero, .loop"])
        , ("R_RISCV_CALL_PLT accept",loadArg "lw")
        , ("size=14",hello), ("R_RISCV_PCREL_LO12_I",hello), ("R_RISCV_CALL_PLT",hello)
        , ("jalr zero",plain [ret])
        , ("addi t2",withCall saved)
        , ("addi t0",withCall ["addi t0 <- zero, 2",call,"addi t0 <- zero, 1","addi a0 <- t0, 0"])
        , ("lw a0",routine "*u32@a0 -> u32@a0" ["lw a0 <- 4[a0]",ret])
        , ("lwu a0",routine "*u32 -> u64" ["lwu a0 <- 4[a0]",ret])
        , ("2047(a0)",routine "*u8 -> u8" ["lbu a0 <- 2047[a0]",ret])
        , ("-2048(a0)",routine "*u8 -> u8" ["lbu a0 <- -2048[a0]",ret])
        , ("padding=7",unlines ["section data","x : u8","x = 1","y : u64","y = 0xffffffffffffffff"])
        , ("size=80",unlines ["section bss","work : array 10 u64","work = reserve"])
        , ("35, 0",unlines ["section rodata","x : array 2 u8","x = b\"#\\0\" # two bytes"])
        , ("_again",plain [".again:",ret] ++ unlines ["g : none -> none","g =",".again:",ret])
        , ("ld s1",plain ["addi sp <- sp, -16","sd 8[sp] <- s1","addi sp <- sp, -16",
                         "ld s1 <- 24[sp]","addi sp <- sp, 32",ret])
        , ("ld ra",withCall ["beq zero, zero, .after",call,".after:"])
        , ("addi a0",routine "u64@a0, u64@a1 -> u64" ["addi a0 <- a1, 1",ret])
        ]
      bad =
        [ ("expected",loadArg "lwu")
        , ("duplicate symbol",plain [ret] ++ plain [ret])
        , ("unknown or reserved register",plain ["addi a8 <- zero, 0",ret])
        , ("clobbered",withCall ["addi a7 <- zero, 1",call,"addi t1 <- a7, 0"])
        , ("got 3 bytes",unlines ["section rodata","x : array 2 u8","x = b\"ab\\0\""])
        , ("expected a pointer",plain ["addi t0 <- zero, 7","lbu a0 <- 0[t0]",ret])
        , ("clobbered",withCall ["addi t0 <- zero, 9",call,"addi t1 <- t0, 0"])
        , ("t0 is unavailable",withCall loop)
        , ("incompatible stack",plain ["beq zero, zero, .join","addi sp <- sp, -16",".join:","jal zero, .join"])
        , ("inconsistent at a join",routine "u64 -> none" ["beq a0, zero, .join","addi t2 <- a0, 0",".join:","addi t1 <- t2, 0",ret])
        , ("unbalanced",plain ["addi sp <- sp, -16",ret])
        , ("12-bit",routine "*u8 -> u8" ["lbu a0 <- 2048[a0]",ret])
        , ("12-bit",plain ["addi t0 <- zero, -2049",ret])
        , ("restore ra",unlines ["section text","extern ext : none -> none","f : none -> none","f =","pseudo call ext",ret])
        , ("restore s11",plain ["addi s11 <- zero, 1",ret])
        , ("restore s1",withCall ["sd 0[sp] <- s1","sd 0[sp] <- zero","ld s1 <- 0[sp]"])
        , ("16-byte",plain ["addi sp <- sp, -8",ret])
        , ("out-of-frame",plain ["sd 0[sp] <- ra",ret])
        , ("not initialized",plain ["addi sp <- sp, -16","sd 0[sp] <- ra","addi sp <- sp, 16",
                                  "addi sp <- sp, -16","ld ra <- 0[sp]","addi sp <- sp, 16",ret])
        , ("unknown local",plain ["jal zero, .other"])
        , ("duplicate label",plain [".again:",".again:",ret])
        , ("unknown routine",plain ["pseudo call missing",ret])
        , ("unknown data",plain ["pseudo lla a0 <- &missing",ret])
        , ("expected a0",routine "u8@a1 -> none" [ret])
        , ("UInt U32",routine "*u32 -> u32" ["lwu a0 <- 0[a0]",ret])
        , ("UInt U64",routine "*u32 -> u64" ["lw a0 <- 0[a0]",ret])
        , ("pointer to U32",routine "*u8 -> u32" ["lw a0 <- 0[a0]",ret])
        , ("bss requires reserve",unlines ["section bss","x : u8","x = 0"])
        , ("does not fit",unlines ["section data","x : u8","x = 256"])
        , ("0..63",routine "u64 -> u64" ["slli a0 <- a0, 64",ret])
        , ("out of range",plain (["beq zero, zero, .far"] ++ replicate 1023 "addi t0 <- zero, 1" ++ [".far:",ret]))
        , ("falls through",plain ["addi t0 <- zero, 1"])
        , ("unreachable",plain [ret, ret])
        , ("unexpected",plain ["call foo",ret]) ]
  forM_ good (uncurry (expect True))
  forM_ bad (uncurry (expect False))
  case compile FprRaw321 Assembly "test.ph" hello of
    Left e | isInfixOf "only supports" e -> pure ()
    _ -> die "raw profile accepted a narrow ABI"
  putStrLn (show (length good) ++ " controls and " ++ show (length bad+1) ++ " expected rejections passed")
