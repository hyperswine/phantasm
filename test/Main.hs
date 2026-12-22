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
expect = expectFor LP64

expectFor :: ABI -> Bool -> String -> String -> IO ()
expectFor abi success fragment src = case compile abi Listing "test.ph" src of
  Left e | not success && isInfixOf fragment e -> pure ()
         | otherwise -> die (src ++ "\nunexpected error: " ++ e ++ "\nexpected " ++ fragment)
  Right listing | success && isInfixOf fragment listing -> pure ()
                | otherwise -> die (src ++ "\nunexpected acceptance or missing listing: " ++ fragment)

main :: IO ()
main = do
  firmwareChecks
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

firmwareChecks :: IO ()
firmwareChecks = do
  hello32 <- readFile "examples/hello32.ph"
  vector <- readFile "examples/virt-trap.ph"
  qos <- readFile "examples/qos-virt.ph"
  let ret = "pseudo ret"
      pair = "struct Pair = { tag:u8, count:u32, size:u16 }\n"
      dev = "registers Port = { tx:u8 @0 wo, idle:u8 @5 ro, cfg:u16 @6 rw }\ndevice serial : Port = 0x10000800\n"
      base = "pseudo mmio t0 <- &serial"
      port ops = dev ++ plain (base:ops ++ [ret])
      z = "extension zicsr\n"
      save = "pseudo irq_save t2"
      restore = "pseudo irq_restore t2"
      trap ops = z ++ unlines (["section text","trap handler : none -> none","handler ="] ++ ops)
      mut ops = pair ++ routine "*mut Pair -> none" (ops ++ [ret])
      good =
        [ (ILP32,"RV32I",hello32)
        , (ILP32,"lw ra, 4(sp)",hello32)
        , (ILP32,"srai a0",routine "u32 -> u32" ["srai a0 <- a0, 31",ret])
        , (ILP32,"lh a0",routine "*u16 -> u32" ["lh a0 <- 0[a0]",ret])
        , (LP64,"lhu a0",routine "*u16 -> u16" ["lhu a0 <- 0[a0]",ret])
        , (LP64,"sraw a0",routine "u64,u64 -> u32" ["sraw a0 <- a0, a1",ret])
        , (LP64,"size=24 align=4",pair ++ "section bss\npairs : array 2 Pair\npairs = reserve\n")
        , (LP64,"sw zero, 4(a0)",mut ["sw Pair.count[a0] <- zero"])
        , (LP64,"Pair.count +4 U32 padding=3",mut [])
        , (LP64,"lw a0, 4(a0)",pair ++ routine "*Pair -> u32" ["lw a0 <- Pair.count[a0]",ret])
        , (LP64,"sb zero",routine "*mut u8 -> *u8" ["sb 0[a0] <- zero",ret])
        , (LP64,"addi t0, t0, -2048",port ["mmio sb Port.tx[t0] <- zero"])
        , (ILP32,"lui t0, 65537",port ["mmio lbu t1 <- Port.idle[t0]"])
        , (LP64,"sh a0, 6(t0)",port ["mmio lhu a0 <- Port.cfg[t0]","mmio sh Port.cfg[t0] <- a0"])
        , (LP64,"mret",vector)
        , (ILP32,"mret",trap ["addi sp <- sp, -16","sw 0[sp] <- a0","csrr a0 <- mtval",
                              "lw a0 <- 0[sp]","addi sp <- sp, 16","mret"])
        , (LP64,"csrrs zero, mstatus, t2",z ++ plain [save,"beq zero, zero, .ok","fence iorw, iorw",".ok:",restore,ret])
        , (LP64,"lbu a0, 5(t0)",qos) ]
      bad =
        [ (ILP32,"RV64",routine "u64 -> none" [ret])
        , (ILP32,"RV64",plain ["addiw t0 <- zero, 1",ret])
        , (ILP32,"RV64",plain ["sllw t0 <- zero, zero",ret])
        , (ILP32,"RV64",routine "*u32 -> u32" ["lwu a0 <- 0[a0]",ret])
        , (ILP32,"0..31",plain ["slli t0 <- zero, 32",ret])
        , (ILP32,"full register",plain ["addi sp <- sp, -16","sd 0[sp] <- ra",ret])
        , (LP64,"full register",plain ["addi sp <- sp, -16","sw 0[sp] <- ra",ret])
        , (LP64,"0..31",plain ["srliw t0 <- zero, 32",ret])
        , (LP64,"20-bit",plain ["lui t0 <- 0x100000",ret])
        , (LP64,"read-only",routine "*u8 -> none" ["sb 0[a0] <- zero",ret])
        , (LP64,"read-only","section rodata\nx : u8\nx = 7\n" ++ plain ["pseudo lla t0 <- &x","sb 0[t0] <- zero",ret])
        , (LP64,"Mutable",routine "*u8 -> *mut u8" [ret])
        , (LP64,"Mutable","section text\nextern change : *mut u8 -> none\n" ++ routine "*u8 -> none" ["pseudo call change",ret])
        , (LP64,"misaligned",routine "*u16 -> none" ["lh t0 <- 1[a0]",ret])
        , (LP64,"misaligned","struct S = { tag:u8, i:u32 @1 }\n")
        , (LP64,"overlapping","struct S = { tag:u32, i:u16 @2 }\n")
        , (LP64,"duplicate field","struct S = { tag:u32, tag:u16 }\n")
        , (LP64,"expected struct",routine "*Missing -> none" [ret])
        , (LP64,"qualified",mut ["lw t1 <- 4[a0]"])
        , (LP64,"qualified",mut ["lw t1 <- Other.count[a0]"])
        , (LP64,"unknown field",mut ["lw t1 <- Pair.missing[a0]"])
        , (LP64,"wrong field",mut ["sb Pair.count[a0] <- zero"])
        , (LP64,"12-bit","struct Big = { far:u8 @2048 }\n" ++ routine "*Big -> u8" ["lbu a0 <- Big.far[a0]",ret])
        , (LP64,"named field",mut ["addi a0 <- a0, 4"])
        , (LP64,"device base","registers D = { x:u32 rw }\ndevice d : D = 1\n")
        , (LP64,"device base","registers D = { x:u8 rw }\ndevice d : D = 0x7ffff800\n")
        , (LP64,"overlapping device",dev ++ "device alias : Port = 0x10000800\n")
        , (LP64,"expected struct",dev ++ routine "*Port -> none" [ret])
        , (LP64,"expected registers",pair ++ "device d : Pair = 0\n")
        , (LP64,"explicit mmio",port ["sb Port.tx[t0] <- zero"])
        , (LP64,"explicit mmio",mut ["mmio lw t1 <- Pair.count[a0]"])
        , (LP64,"write-only",port ["mmio lbu t1 <- Port.tx[t0]"])
        , (LP64,"read-only",port ["mmio sb Port.idle[t0] <- zero"])
        , (LP64,"wrong field",port ["mmio lw t1 <- Port.cfg[t0]"])
        , (LP64,"qualified",port ["mmio sb 0[t0] <- zero"])
        , (LP64,"named field",port ["addi t0 <- t0, 1"])
        , (LP64,"extension zicsr",plain [save,restore,ret])
        , (LP64,"interrupt state",z ++ plain [save,ret])
        , (LP64,"interrupt state",z ++ plain [save,save,restore,ret])
        , (LP64,"live irq_save",z ++ plain [save,"pseudo irq_restore t0",ret])
        , (LP64,"live irq_save",z ++ plain [save,restore,restore,ret])
        , (LP64,"overwrite",z ++ plain [save,"addi t2 <- zero, 1",restore,ret])
        , (LP64,"unavailable",z ++ plain [save,"addi t3 <- t2, 0",restore,ret])
        , (LP64,"interrupt state",z ++ withCall [save,"pseudo call clobber",restore])
        , (LP64,"interrupt state",z ++ plain [save,"beq zero, zero, .end",restore,".end:",ret])
        , (LP64,"interrupt state",z ++ plain [".loop:",save,"bne zero, zero, .loop",restore,ret])
        , (LP64,"trap handler",plain ["mret"])
        , (LP64,"trap handler",plain ["csrw mepc <- zero",ret])
        , (LP64,"use mret",trap [ret])
        , (LP64,"restore t0",trap ["csrr t0 <- mcause","mret"])
        , (LP64,"restore a7",trap ["beq zero, zero, .ok","addi a7 <- zero, 1",".ok:","mret"])
        , (LP64,"leaf",trap ["pseudo call x","mret"])
        , (LP64,"forbidden",trap [save,restore,"mret"])
        , (LP64,"unknown routine",trap ["mret"] ++ plain ["pseudo call handler",ret]) ]
  forM_ good $ \(abi,fragment,src) -> expectFor abi True fragment src
  forM_ bad $ \(abi,fragment,src) -> expectFor abi False fragment src
  putStrLn (show (length good) ++ " firmware controls and " ++ show (length bad) ++ " expected rejections passed")
