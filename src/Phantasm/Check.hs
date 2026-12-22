module Phantasm.Check (check) where

import Control.Monad (foldM, forM_, unless, when)
import qualified Data.Map.Strict as M
import qualified Data.IntMap.Strict as I
import Phantasm.Syntax

type Result a = Either String a
data Fact = Value Ty | Original Reg | Zero | Clobbered Name deriving (Eq,Show)
data State = State { depth :: Int, regs :: M.Map Reg Fact, slots :: I.IntMap Fact }
  deriving (Eq,Show)
type Symbols = M.Map Name (Either Width Sig)

bad :: Line -> String -> Result a
bad l msg = Left (show l ++ ": " ++ msg)

check :: ABI -> [Decl] -> Result ()
check abi decls = do
  when (null decls) (Left "empty input")
  syms <- foldM declare M.empty decls
  forM_ decls $ \d -> case d of
    Routine _ _ _ sig body -> checkBody syms sig body
    _ -> pure ()
  where
    declare env d = do
      let (l,n,t) = case d of
            Object i _ x _ w _ -> (i,x,Left w)
            Extern i x s -> (i,x,Right s)
            Routine i _ x s _ -> (i,x,Right s)
      when (M.member n env) (bad l ("duplicate symbol " ++ n))
      case (abi,t) of
        (FprRaw321,Right (Sig args out)) ->
          unless (all (== UInt U64) args && maybe True (== UInt U64) out)
            (bad l "fpr-raw-321 only supports unboxed 64-bit integer signatures")
        _ -> pure ()
      pure (M.insert n t env)

-- Slots use entry-SP coordinates. Forget the contents of freed storage,
-- even if a later instruction allocates the same addresses again.
entry :: Sig -> State
entry (Sig inputs _) = State 0 (M.fromList facts) I.empty
  where facts = ("zero",Zero) : [(r,Original r) | r <- "ra":savedRegs]
                              ++ zip argumentRegs (map Value inputs)

-- Facts can only be lost at a join. Requeue when a back edge weakens them.
joinState :: Line -> State -> State -> Result State
joinState l a b
  | depth a /= depth b = bad l "incompatible stack depths at control-flow join"
  | otherwise = Right (State (depth a) (M.mergeWithKey same (const M.empty) (const M.empty) (regs a) (regs b))
                                       (I.mergeWithKey same (const I.empty) (const I.empty) (slots a) (slots b)))
  where
    same _ Zero y@(Value (UInt _)) = Just y
    same _ x@(Value (UInt _)) Zero = Just x
    same _ x y | x == y = Just x
               | otherwise = Nothing

checkBody :: Symbols -> Sig -> [(Line,Op)] -> Result ()
checkBody env sig body = do
  labels <- foldM addLabel M.empty (I.toList code)
  edges <- I.traverseWithKey (successors labels) code
  visit edges (I.singleton 0 (entry sig)) [0]
  where
    code = I.fromDistinctAscList (zip [0..] body)
    pcs = I.fromDistinctAscList (zip [0..] (scanl (+) 0 (map (opSize . snd) body)))
    addLabel m (i,(l,Label n))
      | M.member n m = bad l ("duplicate label ." ++ n)
      | otherwise = Right (M.insert n i m)
    addLabel m _ = Right m
    successors labels i (l,op) = case op of
      Ret -> pure []
      Jump n -> (:[]) <$> target n 1048576
      Beq _ _ n -> (:) <$> target n 4096 <*> next
      _ -> next
      where
        next | I.member (i+1) code = pure [i+1]
             | otherwise = bad l "routine falls through its end"
        target n limit = case M.lookup n labels of
          Nothing -> bad l ("unknown local label ." ++ n)
          Just j -> do
            let delta = (pcs I.! j) - (pcs I.! i)
            when (delta < -limit || delta >= limit) (bad l ("branch to ." ++ n ++ " is out of range"))
            pure j
    visit _ states [] = case I.lookupMin (I.difference code states) of
      Just (_,(l,_)) -> bad l "unreachable instruction or label"
      Nothing -> pure ()
    visit edges states (i:todo) = do
      let (l,op) = code I.! i
      out <- step env sig l op (states I.! i)
      (states',todo') <- foldM (propagate out) (states,todo) (edges I.! i)
      visit edges states' todo'
    propagate out (states,todo) j = do
      let old = I.lookup j states
      new <- maybe (pure out) (joinState (fst (code I.! j)) out) old
      if Just new == old then pure (states,todo)
        else pure (I.insert j new states,j:todo)

step :: Symbols -> Sig -> Line -> Op -> State -> Result State
step env (Sig _ result) l op s = case op of
  Label _ -> pure s
  Jump _ -> pure s
  Beq a b _ -> get a >> get b >> pure s
  Addi "sp" "sp" k -> do
    let d = depth s - k
    when (d < 0 || d `mod` 16 /= 0) (err "stack must remain 16-byte aligned at or below entry sp")
    pure s { depth = d, slots = I.filterWithKey (\i _ -> i >= -d) (slots s) }
  Addi dst src k -> do
    x <- get src
    if k == 0 then put dst x else case x of
      Original _ -> err "cannot do arithmetic on an opaque entry value"
      Value (Ptr w) -> put dst (Value (Ptr w))
      _ -> put dst (Value (UInt U64))
  Add d a b -> word a >> word b >> put d (Value (UInt U64))
  BitOp _ d a _ -> word a >> put d (Value (UInt U64))
  Address dst n -> case M.lookup n env of
    Just (Left w) -> put dst (Value (Ptr w))
    _ -> err ("unknown data symbol " ++ n)
  Save off src -> do
    i <- slot off
    x <- get src
    pure s { slots = I.insert i x (slots s) }
  ReadMem Ld dst off "sp" -> do
    i <- slot off
    maybe (err "stack slot not initialized consistently on all paths") (put dst) (I.lookup i (slots s))
  ReadMem _ _ _ "sp" -> err "only full-width ld and sd are supported on the stack"
  ReadMem kind dst _ base -> do
    x <- get base
    let (pointee,regWidth) = case kind of
          Lbu -> (U8,U8)
          Lw -> (U32,U32)   -- sign-extended LP64 register representation
          Lwu -> (U32,U64)  -- arithmetic zero extension
          Ld -> (U64,U64)
    unless (x == Value (Ptr pointee))
      (err ("expected a pointer to " ++ show pointee ++ " in " ++ base ++ ", found " ++ show x))
    put dst (Value (UInt regWidth))
  Call n -> case M.lookup n env of
    Just (Right (Sig args out)) -> do
      forM_ (zip argumentRegs args) (uncurry expect)
      let kept = foldr (\r -> M.insert r (Clobbered n)) (regs s) ("ra":argumentRegs ++ temps)
      pure s { regs = maybe kept (\ty -> M.insert "a0" (Value ty) kept) out }
    _ -> err ("unknown routine " ++ n)
  Ret -> do
    when (depth s /= 0) (err "unbalanced stack at return")
    forM_ ("ra":savedRegs) $ \r ->
      unless (M.lookup r (regs s) == Just (Original r)) (err ("restore " ++ r ++ " before returning"))
    forM_ result (expect "a0")
    pure s
  where
    err = bad l
    get r = case M.lookup r (regs s) of
      Just (Clobbered n) -> err (r ++ " was clobbered by the call to " ++ n ++ ". Save it or reload it after the call.")
      Just x -> Right x
      Nothing -> err (r ++ " is unavailable (uninitialized or inconsistent at a join)")
    put r x
      | r == "sp" || r == "zero" = err ("invalid destination " ++ r)
      | otherwise = pure s { regs = M.insert r x (regs s) }
    word r = expect r (UInt U64)
    expect r ty = do
      x <- get r
      unless (x == Value ty || (x == Zero && isInteger ty))
        (err ("expected " ++ show ty ++ " in " ++ r ++ ", found " ++ show x))
    isInteger (UInt _) = True
    isInteger _ = False
    slot off
      | off < 0 || off + 8 > depth s || off `mod` 8 /= 0 = err "unaligned or out-of-frame stack slot"
      | otherwise = pure (off - depth s)
