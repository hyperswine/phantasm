module Phantasm.Check (check, loadWidths, storeWidth) where

import Control.Monad (foldM, forM_, unless, when)
import Data.Char (isDigit)
import Data.List (stripPrefix)
import qualified Data.Map.Strict as M
import qualified Data.IntMap.Strict as I
import Phantasm.Syntax
import Phantasm.Layout

data Fact = Value Ty | Original Reg | Zero | Clobbered Name deriving (Eq,Show)
data State = State { depth :: Int, regs :: M.Map Reg Fact, slots :: I.IntMap Fact,
                     mask :: Maybe (Reg,Line) } deriving (Eq,Show)

check :: ABI -> [Decl] -> Result Env
check abi decls = do
  when (null decls) (Left "empty input")
  env <- environment abi decls
  forM_ decls $ \d -> case d of
    Routine _ kind _ sig body -> checkBody env kind sig body
    _ -> pure ()
  pure env

preserved :: Kind -> [Reg]
preserved k = "ra":savedRegs ++ if k == Trap then argumentRegs ++ temps else []

-- Slots use entry-SP coordinates. Forget the contents of freed storage,
-- even if a later instruction allocates the same addresses again.
entry :: Kind -> Sig -> State
entry kind (Sig inputs _) = State 0 (M.fromList facts) I.empty Nothing
  where facts = ("zero",Zero) : [(r,Original r) | r <- preserved kind]
                              ++ zip argumentRegs (map Value inputs)

-- Facts can only be lost at a join. Requeue when a back edge weakens them.
joinState :: Line -> State -> State -> Result State
joinState l a b
  | mask a /= mask b = bad l "incompatible interrupt state at control-flow join"
  | depth a /= depth b = bad l "incompatible stack depths at control-flow join"
  | otherwise = Right (State (depth a) (M.mergeWithKey same (const M.empty) (const M.empty) (regs a) (regs b))
                                       (I.mergeWithKey same (const I.empty) (const I.empty) (slots a) (slots b)) (mask a))
  where
    same _ Zero y@(Value (UInt _)) = Just y
    same _ x@(Value (UInt _)) Zero = Just x
    same _ x y | x == y = Just x
               | otherwise = Nothing

-- A label as the source spells it, without the prefix of its macro expansion.
written :: Name -> String
written n = case span isDigit <$> stripPrefix "m$" n of
  Just (_,rest) | Just s <- stripPrefix "_local_" rest -> '.':s
                | Just s <- stripPrefix "_num_" rest -> s
  _ -> '.':n

checkBody :: Env -> Kind -> Sig -> [(Line,Op)] -> Result ()
checkBody env kind sig body = do
  labels <- foldM addLabel M.empty (I.toList code)
  edges <- I.traverseWithKey (successors labels) code
  visit edges (I.singleton 0 (entry kind sig)) [0]
  where
    code = I.fromDistinctAscList (zip [0..] body)
    pcs = I.fromDistinctAscList (zip [0..] (scanl (+) 0 (map (opSize . snd) body)))
    addLabel m (i,(l,Label n))
      | M.member n m = bad l ("duplicate label " ++ written n)
      | otherwise = Right (M.insert n i m)
    addLabel m _ = Right m
    successors labels i (l,op) = case op of
      Ret -> pure []
      Mret -> pure []
      Jump n -> (:[]) <$> target n 1048576
      Branch _ _ _ n -> (:) <$> target n 4096 <*> next
      _ -> next
      where
        next | I.member (i+1) code = pure [i+1]
             | otherwise = bad l "routine falls through its end"
        target n limit = case M.lookup n labels of
          Nothing -> bad l ("unknown local label " ++ written n)
          Just j -> do
            let delta = (pcs I.! j) - (pcs I.! i)
            when (delta < -limit || delta >= limit) (bad l ("branch to " ++ written n ++ " is out of range"))
            pure j
    visit _ states [] = case I.lookupMin (I.difference code states) of
      Just (_,(l,_)) -> bad l "unreachable instruction or label"
      Nothing -> pure ()
    visit edges states (i:todo) = do
      let (l,op) = code I.! i
      out <- step env kind sig l op (states I.! i)
      (states',todo') <- foldM (propagate out) (states,todo) (edges I.! i)
      visit edges states' todo'
    propagate out (states,todo) j = do
      let old = I.lookup j states
      new <- maybe (pure out) (joinState (fst (code I.! j)) out) old
      if Just new == old then pure (states,todo)
        else pure (I.insert j new states,j:todo)

-- Sign extension is part of the register contract, including for u32
-- arguments on LP64. Stores explicitly select the low bits of an integer.
loadWidths :: Width -> Load -> (Width,Width)
loadWidths w k = case k of
  Lb -> (U8,w)
  Lbu -> (U8,U8)
  Lh -> (U16,w)
  Lhu -> (U16,U16)
  Lw -> (U32,U32)
  Lwu -> (U32,U64)
  Ld -> (U64,U64)

storeWidth :: Store -> Width
storeWidth Sb = U8
storeWidth Sh = U16
storeWidth Sw = U32
storeWidth Sd = U64

step :: Env -> Kind -> Sig -> Line -> Op -> State -> Result State
step env kind (Sig _ result) l op s = case op of
  Label _ -> pure s
  Jump _ -> pure s
  Branch _ a b _ -> get a >> get b >> pure s
  Immediate Addi "sp" "sp" k -> do
    let d = depth s - k
    when (d < 0 || d `mod` 16 /= 0) (err "stack must remain 16-byte aligned at or below entry sp")
    pure s { depth = d, slots = I.filterWithKey (\i _ -> i >= -d) (slots s) }
  Immediate Addi dst src k -> do
    x <- get src
    if k == 0 then put dst x else case x of
      Original _ -> err "cannot do arithmetic on an opaque entry value"
      Value (Ptr _ (Record _)) -> err "use a named field on a struct or device pointer"
      Value (Ptr _ (Cell w)) -> do
        unless (k `mod` width w == 0) (err "misaligned pointer displacement")
        put dst x
      _ -> put dst word
  Immediate k d a v -> do
    let narrow = k `elem` [Addiw,Slliw,Srliw,Sraiw]
        limit = if narrow || wlen == U32 then 31 else 63
    when (k `elem` [Slli,Srli,Srai,Slliw,Srliw,Sraiw] && (v < 0 || v > limit))
      (err ("shift must be in 0.." ++ show limit))
    integer a >> arithmetic d narrow
  Binary k d a b -> integer a >> integer b >> arithmetic d (k `elem` [Addw,Subw,Sllw,Srlw,Sraw])
  Lui d v -> do
    when (v < 0 || v >= 2^(20::Int)) (err "lui requires an unsigned 20-bit field")
    put d word
  Address dst n -> case M.lookup n table of
    Just (DataPtr t) -> put dst (Value t)
    _ -> err ("unknown data symbol " ++ n)
  DeviceBase dst n -> case M.lookup n table of
    Just (PeripheralBase typ _) -> put dst (Value (Ptr IORegion (Record typ)))
    _ -> err ("unknown device " ++ n)
  WriteMem Memory k off "sp" src -> do
    i <- slot off (storeWidth k)
    x <- get src
    pure s { slots = I.insert i x (slots s) }
  ReadMem Memory k dst off "sp" -> do
    when (k == Lwu) (err "lwu cannot restore a stack slot")
    i <- slot off (fst (loadWidths wlen k))
    maybe (err "stack slot not initialized consistently on all paths") (put dst) (I.lookup i (slots s))
  ReadMem space k dst off base -> do
    let (pointee,out) = loadWidths wlen k
    checkWidth abi l out
    access space False base off pointee
    put dst (Value (UInt out))
  WriteMem space k off base src -> do
    access space True base off (storeWidth k)
    integer src
    pure s
  Fence -> pure s
  Call n -> do
    when (kind == Trap) (err "trap handlers must be leaf routines")
    unmasked
    case M.lookup n table of
      Just (Procedure (Sig args out)) -> do
        forM_ (zip argumentRegs args) (uncurry expect)
        let kept = foldr (\r -> M.insert r (Clobbered n)) (regs s) ("ra":argumentRegs ++ temps)
        pure s { regs = maybe kept (\ty -> M.insert "a0" (Value ty) kept) out }
      _ -> err ("unknown routine " ++ n)
  Mask r -> do
    irqAllowed
    unmasked
    -- Reserve the register. No code can copy, spill or overwrite the
    -- saved MIE bit until the matching restore consumes it.
    writable r
    pure s { regs = M.delete r (regs s), mask = Just (r,l) }
  Restore r -> do
    irqAllowed
    unless (Just r == fmap fst (mask s)) (err "irq_restore needs the live irq_save register")
    pure s { regs = M.insert r word (regs s), mask = Nothing }
  ReadCSR d _ -> inTrap >> put d word
  WritePC r -> inTrap >> integer r >> pure s
  Mret -> inTrap >> finish
  Ret -> do
    when (kind == Trap) (err "use mret to exit a trap")
    finish
  where
    err = bad l
    table = symbols env
    abi = profile env
    wlen = native abi
    word = Value (UInt wlen)
    inTrap = unless (kind == Trap) (err "instruction requires a trap handler")
    irqAllowed = do
      unless (csr env) (err "irq operations require extension zicsr")
      when (kind == Trap) (err "interrupt mask operations are forbidden in a trap")
    unmasked = unless (mask s == Nothing) (err "restore interrupt state before another save, call or return")
    finish = do
      unmasked
      when (depth s /= 0) (err "unbalanced stack at return")
      forM_ (preserved kind) $ \r ->
        unless (M.lookup r (regs s) == Just (Original r)) (err ("restore " ++ r ++ " before returning"))
      forM_ result (expect "a0")
      pure s
    get r = case M.lookup r (regs s) of
      Just (Clobbered n) -> err (r ++ " was clobbered by the call to " ++ n ++ ". Save it or reload it after the call.")
      Just x -> Right x
      Nothing -> err (r ++ " is unavailable (uninitialized or inconsistent at a join)")
    writable r = do
      when (r == "sp" || r == "zero") (err ("invalid destination " ++ r))
      when (Just r == fmap fst (mask s)) (err "cannot overwrite irq_save register")
    put r x = do
      writable r
      pure s { regs = M.insert r x (regs s) }
    arithmetic r narrow = do
      when (narrow && wlen /= U64) (err "word instruction requires RV64")
      put r (if narrow then Value (UInt U32) else word)
    integer r = do
      x <- get r
      case x of
        Zero -> pure ()
        Value (UInt _) -> pure ()
        _ -> err ("expected an integer in " ++ r)
    expect r ty = do
      x <- get r
      let compatible = case (ty,x) of
            (UInt _,Zero) -> True
            (Ptr ReadOnly t, Value (Ptr Mutable u)) -> t == u
            _ -> x == Value ty
      unless compatible (err ("expected " ++ show ty ++ " in " ++ r ++ ", found " ++ show x))
    slot (At off) w
      | w /= wlen = err "stack saves and restores require full register width"
      | off < 0 || off + width w > depth s || off `mod` width w /= 0 = err "unaligned or out-of-frame stack slot"
      | otherwise = pure (off - depth s)
    slot _ _ = err "stack needs a numeric offset"
    access space writing base off w = do
      checkWidth abi l w
      x <- get base
      case x of
        Value (Ptr region t) -> do
          when (writing && region == ReadOnly) (err "cannot store through a read-only pointer")
          unless ((region == IORegion) == (space == MMIO)) (err "mmio access requires a device pointer and explicit mmio marker")
          case (t,off) of
            (Cell u,At n) | u == w -> unless (n `mod` width w == 0) (err "misaligned offset")
            (Record typ,Member owner fld) | typ == owner ->
              case M.lookup fld (fields (plans env M.! typ)) of
                Nothing -> err ("unknown field " ++ typ ++ "." ++ fld)
                Just f -> do
                  when (position f > 2047) (err "field outside signed 12-bit offset range")
                  unless (fieldWidth f == w) (err "wrong field access width")
                  when (writing && permission f == ROField) (err "read-only register")
                  when (not writing && permission f == WOField) (err "write-only register")
            (Record _,_) -> err "expected a qualified field of the pointed-to layout"
            _ -> wrongPointer x
        _ -> wrongPointer x
      where wrongPointer x = err ("expected a pointer to " ++ show w ++ " in " ++ base ++ ", found " ++ show x)
