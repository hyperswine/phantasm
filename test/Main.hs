module Main (main) where

import Control.Monad (forM_, unless)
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
  entryChecks
  macroChecks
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
        , ("addi t0, zero, -1",plain ["addi t0 <- zero, -1",ret])
        , (".Lph_2_done",plain ["jal zero, .done",".done:",ret])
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
        , ("unexpected",plain ["call foo",ret])
        , ("expected",plain ["addi t0 <- zero, - 1",ret])
        , ("expected",plain ["jal zero, . done",".done:",ret]) ]
  forM_ good (uncurry (expect True))
  forM_ bad (uncurry (expect False))
  -- A foreign declaration is a call in the other direction. Reject a
  -- stale manifest even when the same register names work at both widths.
  forM_ [(FprRaw32V1,"u32","fpr-raw-rv32-v1"),(FprRaw64V1,"u64","fpr-raw-rv64-v1")] $ \(abi,word,profile) -> do
    let source = unlines ["section text","extern fp : " ++ word ++ "@a0 -> " ++ word ++ "@a0",
                          "export peer : " ++ word ++ "@a0 -> " ++ word ++ "@a0","peer =",ret]
        valid = unlines [profile,"export fp 1","import peer 1"]
        run text = compileWithContract abi (Just ("word.wordabi",text)) Assembly "word.ph" source
        refused text needle = case run text of
          Left e | isInfixOf needle e -> pure ()
          other -> die ("contract " ++ show text ++ ": wanted " ++ show needle ++ ", got " ++ show other)
    either die (const (pure ())) (run valid)
    -- A contract saved with CRLF line ends or blank lines is the same contract.
    either die (const (pure ())) (run (concatMap (++ "\r\n\r\n") (lines valid)))
    -- Each refusal names the contract line and the symbol, so a stale
    -- file is not reported as one catch-all mismatch.
    refused (valid ++ "import peer 1") "word.wordabi:4: `peer` is listed twice"
    refused (profile ++ "\nexport fp 2\nimport peer 1") "word.wordabi:2: the compiler exports `fp` with 2 arguments, but the extern here takes 1"
    refused "bad\nexport fp 1" "word.wordabi:1: the contract is for `bad`"
    refused (profile ++ "\nimport fp 1") "word.wordabi:2: the compiler imports `fp`, but this file declares it extern"
    refused (valid ++ "import missing 1") "word.wordabi:4: the compiler imports `missing`, but this file has no `export missing`"
    refused (profile ++ "\nimport peer 1") "2: extern `fp` is not exported by the contract word.wordabi"
    refused (valid ++ "export fp") "word.wordabi:4: expected `export NAME COUNT`"
    refused "" "the word ABI contract is empty"
    -- The word rule binds externs and exports only: a private helper in a
    -- bridge keeps the ordinary signature rules.
    forM_ ["u8@a0 -> u8@a0","none -> none","*u8@a0 -> *u8@a0"] $ \sig -> do
      let crossing = unlines ["section text","export f : " ++ sig,"f =",ret]
      either (const (pure ())) (const (die "accepted non-word signature")) (compile abi Assembly "word.ph" crossing)
      either (const (pure ())) (const (die "accepted non-word extern")) (compile abi Assembly "word.ph" ("extern g : " ++ sig ++ "\n" ++ plain [ret]))
    either die (const (pure ())) (compile abi Assembly "word.ph" (plain [ret]))
  case compileWithContract LP64 (Just ("word.wordabi","lp64\n")) Assembly "word.ph" (plain [ret]) of
    Left e | isInfixOf "--contract needs --abi" e -> pure ()
    _ -> die "accepted a contract under a standard ABI"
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

-- Intent: expansion must have the same proof obligations and byte costs as
-- handwritten code, while private labels and relocation anchors never alias.
macroChecks :: IO ()
macroChecks = do
  let ret = "pseudo ret"
      def sig eq body = unlines ([sig,eq] ++ map ("  " ++) body)
      load k = def ("fetch : macro " ++ k ++ " Reg Reg Val") "fetch 'op 'd 'p 'off ="
                 ["'op 'd <- 'off['p]"]
      get k args = load k ++ routine "*u32 -> u32" ["fetch " ++ args,ret]
      loop = def "loop : macro Reg" "loop 'n ="
               ["1:","beq 'n, zero, 2f","addi 'n <- 'n, -1","jal zero, 1b","2:"]
      nested = loop ++ def "twice : macro Reg" "twice 'n =" ["loop 'n","loop 'n"]
               ++ routine "u64 -> u64" ["twice a0",ret]
      layout rows = unlines ("layout Pair =":map ("  " ++) rows)
      fields = def "member : macro Ident Type Val" "member 'n 't 'o =" ["field 'n : 't @'o"]
      pair = fields ++ layout ["member tag u8 0","pad 3","member count u32 4","field end : u16 @8","pad 2"]
      named = def "read_field : macro Type Ident" "read_field 't 'f =" ["lw a0 <- 't.'f[a0]"]
      accessPair = pair ++ named ++ routine "*Pair -> u32" ["read_field Pair count",ret]
      bytes = def "ptr : macro Reg Ident" "ptr 'dst 'sym =" ["pseudo lla 'dst <- &'sym"]
              ++ unlines ["section rodata","msg : u8","msg = 1"] ++ plain ["ptr t0 msg","ptr t1 msg",ret]
      buildName = def "place : macro Ident Ident" "place 'x 'y =" [".{{'x}_{'y}}:"]
      plus = def "combine : macro Binary Reg Reg" "combine 'f 'a 'b =" ["'f 'a <- 'a, 'b"]
      tick = def "tick : macro" "tick =" ["addi t0 <- zero, 1"]
      -- A private label handed to another macro, next to a caller label of
      -- the same name. The branch must reach the private one or be refused.
      skip = def "skip : macro Reg Ident" "skip 'r 'to =" ["beq 'r, zero, .'to"]
      pass = def "pass : macro Reg Ident" "pass 'r 'to =" ["skip 'r 'to"]
      bump arg = skip ++ pass ++ def "bump : macro Reg" "bump 'r =" ["pass 'r " ++ arg,"addi 'r <- 'r, 1",".done:"]
      twoDone arg = bump arg ++ routine "u64 -> u64" ["bump a0","addi a0 <- a0, 100",".done:",ret]
      -- The same word may still name a field while a private label has it.
      fieldWord = "struct Pair = { done:u32 }\n"
        ++ def "get : macro Ident" "get 'f =" ["lw a0 <- Pair.'f[a0]"]
        ++ def "wrap : macro" "wrap =" ["get done",".done:"] ++ routine "*Pair -> u32" ["wrap",ret]
      deep n = "m" ++ show (n :: Int)
      tree fan n = concat [def (deep i ++ " : macro") (deep i ++ " =")
                       (if i == n then ["addi t0 <- zero, 0"] else replicate fan (deep (i+1))) | i <- [0..n]]
                   ++ plain ["m0",ret]
      yes =
        [ ("macro twice#1",nested), ("m$2_num_2",nested), ("m$3_num_2",nested)
        , ("bytes=24 instructions=6",nested), ("in twice#1 -> line 10: in loop#2",nested)
        , ("reads=a0 writes=a0 memory=Memory:lw:read4",get "Instr" "lw a0 a0 0")
        , ("reads=- writes=t0",tick ++ plain ["tick",ret])
        , ("addi a0, a0, 1",def "step : macro Imm Reg Val" "step 'op 'r 'k =" ["'op 'r <- 'r, 'k"]
                              ++ routine "u64 -> u64" ["step addi a0 1",ret])
        , ("bne a0, zero",def "when_if : macro Branch Reg Ident" "when_if 'b 'r 't =" ["'b 'r, zero, .'t"]
                            ++ routine "u64 -> none" ["when_if bne a0 out",".out:",ret])
        , ("lw a0, 4(a0)",accessPair), ("layout Pair size=12 align=4",accessPair)
        , ("pad 2 at +10",accessPair), ("in member#",accessPair)
        , ("add a0, a0, a0",plus ++ routine "u64 -> u64" ["combine add a0 a0",ret])
        , ("_a_b:",buildName ++ plain ["place a b",ret])
        , ("local_top",def "spin : macro" "spin =" [".top:","jal zero, .top"] ++ plain ["spin"])
        , ("m$1_num_1",def "spin : macro" "spin =" ["01:","beq zero, zero, 2f","jal zero, 1b","2:"]
                        ++ plain ["spin",ret])
        , ("stack-adjustments=[-16,16]",def "frame : macro" "frame =" ["addi sp <- sp, -16","addi sp <- sp, 16"] ++ plain ["frame",ret])
        , ("beq a0, zero, .Lph_13_m$1_local_done",twoDone ".done"), ("args=[a0 .m$1_local_done]",twoDone ".done")
        , ("lw a0, 0(a0)",fieldWord)
        , (".Lhi_3_2",bytes) ]
      no =
        [ ("recursive macro",def "a : macro" "a =" ["b"] ++ def "b : macro" "b =" ["a"] ++ plain [ret])
        , ("limit exceeded",tree 1 32), ("expansion limit",tree 2 16)
        , ("duplicate macro",tick ++ tick ++ plain [ret])
        , ("reserved macro name macro",def "macro : macro" "macro =" [ret] ++ plain [ret])
        , ("duplicate macro parameter",def "m : macro Reg Reg" "m 'x 'x =" [ret])
        , ("unknown parameter",def "m : macro" "m =" ["addi 'x <- zero, 0"])
        , ("wrong kind",def "m : macro Val" "m 'x =" ["addi 'x <- zero, 0"])
        , ("wrong kind",def "m : macro Load Reg Reg" "m 'op 'a 'b =" ["'op 'a <- 'b, 1"] ++ plain [ret])
        , ("wrong kind",def "m : macro Load Reg Reg Ident" "m 'op 'a 'b 't =" ["'op 'a, 'b, .'t"] ++ plain [ret])
        , ("expected Imm mnemonic",def "step : macro Imm Reg Val" "step 'op 'r 'k =" ["'op 'r <- 'r, 'k"]
                    ++ routine "u64 -> u64" ["step add a0 1",ret])
        , ("expected Branch mnemonic",def "when_if : macro Branch Reg Ident" "when_if 'b 'r 't =" ["'b 'r, zero, .'t"]
                       ++ routine "u64 -> none" ["when_if addi a0 out",".out:",ret])
        , ("argument of fetch",get "Load" "lw a0 a0")
        , ("too many arguments",get "Load" "lw a0 a0 0 t0")
        , ("unknown or reserved register",get "Load" "lw r3 a0 0")
        , ("expected Load mnemonic",get "Load" "sw a0 a0 0")
        , ("wrong instruction class",get "Instr" "sw a0 a0 0")
        , ("expected Binary mnemonic",plus ++ plain ["combine sb a0 a0",ret])
        , ("12-bit",get "Load" "lw a0 a0 2048")
        , ("misaligned",get "Load" "lw a0 a0 1")
        , ("pointer to U8",get "Load" "lbu a0 a0 0")
        , ("duplicate label",buildName ++ plain ["place a_b c","place a b_c",ret])
        , ("unresolved numeric",def "bad : macro" "bad =" ["1:","jal zero, 1f"])
        , ("duplicate macro label",def "bad : macro" "bad =" ["1:","1:",ret])
        , ("unknown macro label",def "bad : macro" "bad =" ["jal zero, .caller"])
        , ("label done is ambiguous",twoDone "done"), ("unknown macro label",twoDone ".other")
        , ("without the dot",skip ++ routine "u64 -> none" ["skip a0 .out",".out:",ret])
        , ("only be used as a label",def "name : macro Ident" "name 'n =" ["pseudo call 'n"]
             ++ def "bad : macro" "bad =" ["name .here",".here:"] ++ plain ["bad",ret])
        , ("unknown operand kind Foo",def "m : macro Reg Foo" "m 'a 'b =" [ret])
        , ("argument of tick2 (Reg)",def "tick2 : macro Reg" "tick2 'r =" ["addi 'r <- zero, 1"] ++ plain ["tick2",ret])
        , ("out of range",tick ++ plain (["beq zero, zero, .out"] ++ replicate 1024 "tick" ++ [".out:",ret]))
        , ("unbalanced",def "push : macro" "push =" ["addi sp <- sp, -16"] ++ plain ["push",ret])
        , ("gap or overlap",layout ["field a:u8 @0","field b:u32 @4"])
        , ("gap or overlap",layout ["field a:u32 @0","field b:u8 @1"])
        , ("misaligned",layout ["pad 1","field b:u32 @1"])
        , ("tail padding",layout ["field a:u32 @0","field b:u8 @4"])
        , ("invalid layout",layout ["pad 0"])
        , ("duplicate field",layout ["field a:u8 @0","field a:u8 @1"])
        , ("instruction inside layout",tick ++ layout ["tick"])
        , ("outside layout",fields ++ plain ["member f u32 0",ret])
        , ("scalar type",fields ++ layout ["member f Pair 0"])
        , ("unsigned 20-bit",def "hi : macro Val" "hi 'v =" ["lui t0 <- 'v"] ++ plain ["hi -1",ret])
        , ("unused macro",def "bad : macro" "bad =" ["lbu a0 <- 0[a0]"]
                        ++ routine "*u32 -> u32" ["lw a0 <- 0[a0]",ret])
        , ("expecting name",def "spin : macro" "spin =" [". top:","jal zero, .top"] ++ plain ["spin"])
        , ("duplicate macro label",def "bad : macro" "bad =" ["01:","1:",ret]) ]
  forM_ yes (uncurry (expect True))
  forM_ no (uncurry (expect False))
  expectFor ILP32 True "lw a0, 0(a0)" (get "Load" "lw a0 a0 0")
  expectFor ILP32 False "u64 requires RV64" (fields ++ layout ["member wide u64 0"])
  expectFor ILP32 True "lw a0, 4(a0)" accessPair
  let assembly src = compile LP64 Assembly "test.ph" src
  unless (assembly (get "Load" "lw a0 a0 0") == assembly (routine "*u32 -> u32" ["lw a0 <- 0[a0]",ret]))
    (die "load macro changed the assembly")
  putStrLn (show (length yes + length no + 4) ++ " macro and layout checks passed")

entryChecks :: IO ()
entryChecks = do
  let entry s body = unlines (["section text","export f : entry " ++ s,"f:"] ++ body)
      ret = "pseudo ret"
      unit = entry "() -> ()"
      generated = unlines ["finish : macro","finish =","  pseudo ret",
        "make : macro Ident","make 'fn =","  export 'fn : entry (a0 : u32) -> (a0 : u32)",
        "  'fn:","  .again:","  beq zero, zero, .again","  finish",
        "section text","make f","make g"]
  forM_ [LP64, ILP32] $ \abi -> do
    expectFor abi True "macro-total make calls=2 inclusive-bytes=16 inclusive-instructions=4 exclusive-bytes=8 exclusive-instructions=2" generated
    expectFor abi True "entry (a0 : *mut u8) -> (a0 : u8)" (entry "(a0 : *mut u8) -> (a0 : u8)" ["lbu a0 <- 0[a0]",ret])
    let old = routine "u32 -> u32" [ret]
        new = unlines ["section text","f : entry (a0 : u32) -> (a0 : u32)","f:",ret]
    case (compile abi Assembly "-" old,compile abi Assembly "-" new) of
      (Right a,Right b) | a == b -> pure ()
      _ -> die "entry lowering changed assembly"
  -- Each generated entry has its own labels, named or numeric, like a routine.
  let two f g = unlines (["pair : macro Ident Ident","pair 'f 'g ="]
        ++ ["  export 'f : entry (a0 : u64) -> (a0 : u64)","  'f:"] ++ f
        ++ ["  'g : entry (a0 : u64) -> (a0 : u64)","  'g:"] ++ g ++ ["section text","pair a b"])
      skip l d = ["  beq a0, zero, " ++ l,"  addi a0 <- a0, 1","  " ++ d,"  " ++ ret]
      out = skip ".out" ".out:"
      -- Only expansion shows that make starts a new entry between label and jump.
      caught = "wrap : macro Ident\nwrap 'f =\n  .out:\n  jal zero, .out\n  make 'f\n  jal zero, .out\n"
  expect True ".Lph_9_1_m$1_local_out" (two out out)
  expect True "m$1_num_1" (two (skip "1f" "1:") (skip "1f" "1:"))
  expect True "m$1_num_1" (two (skip "1f" "01:") (skip "01f" "1:"))
  expect False "label .out belongs to another entry of this macro" (two out ["  jal zero, .out"])
  expect False "unresolved numeric label 1b" (two (skip "1f" "1:") ["  jal zero, 1b"])
  expect False "duplicate macro label .out" (two out (out ++ ["  .out:"]))
  expect False "unknown local label .out" (unlines ["make : macro Ident","make 'f =",
    "  'f : entry () -> ()","  'f:","  beq zero, zero, .on","  .on:"] ++ caught ++ unit ["wrap g"])
  -- A branch label that lost its dot is reported where it stands.
  expect False "4: missing entry contract for loop (a branch label is written .loop:)" (unit ["loop:",ret])
  expect False "5: missing entry contract for loop" (unit ["addi t0 <- zero, 1","loop:",ret])
  expect False "empty routine f" (unit [])
  expect True "mret" (unlines ["extension zicsr","section text","trap irq : entry () -> ()","irq:","mret"])
  expect True "R_RISCV_CALL_PLT g" (unlines ["section text","extern g : entry () -> ()"] ++ unit
    ["addi sp <- sp, -16","sd 8[sp] <- ra","pseudo call g","ld ra <- 8[sp]","addi sp <- sp, 16",ret])
  forM_ [("invalid entry",entry "(a1 : u8) -> ()" [ret]),
         ("invalid entry",entry "(a0 : u8, a0 : u8) -> ()" [ret]),
         ("invalid entry",entry "() -> (a1 : u8)" [ret]),
         ("invalid entry",entry "() -> (a0 : u8, a1 : u8)" [ret]),
         ("matching entry",unlines ["section text","f : entry () -> ()","g:",ret]),
         ("missing entry",unlines ["section text","g:",ret]),
         ("restore s0",unit ["addi s0 <- zero, 1",ret]),
         ("unbalanced stack",unit ["addi sp <- sp, -16",ret]),
         ("unavailable",entry "() -> (a0 : u8)" [ret]),
         ("restore ra",unlines ["section text","extern g : entry () -> ()"] ++ unit ["pseudo call g",ret]),
         ("trap needs",unlines ["extension zicsr","section text","trap irq : entry (a0 : u32) -> ()","irq:","mret"]),
         ("duplicate symbol",generated ++ "make f\n")] $ \(msg,src) -> expect False msg src
  putStrLn "Entry contracts, generated labels, ABI checks and macro totals passed"
