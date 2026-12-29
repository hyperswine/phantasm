module Phantasm.Layout where

import Control.Monad (foldM, forM_, unless, when)
import qualified Data.Map.Strict as M
import Data.Maybe (fromMaybe)
import Phantasm.Syntax

type Result a = Either String a

bad :: Line -> String -> Result a
bad l msg = Left (show l ++ ": " ++ msg)

data FieldInfo = Info { position :: Int, fieldWidth :: Width, permission :: Access }
data Plan = Plan { deviceOnly :: Bool, bytes :: Int, alignment :: Int, fields :: M.Map Name FieldInfo }
type Plans = M.Map Name Plan
data Symbol = DataPtr Ty | PeripheralBase Name Integer | Procedure Sig | Handler
data Env = Env { profile :: ABI, csr :: Bool, plans :: Plans, symbols :: M.Map Name Symbol }

-- One layout for the checker, the listing and the assembler. Explicit
-- offsets can leave gaps but may never reorder or alias fields.
plan :: ABI -> Line -> LayoutKind -> [Field] -> Result Plan
plan abi l kind fs = do
  (size,align,table) <- foldM add (0,1,M.empty) fs
  when (M.null table) (bad l "layout needs at least one field")
  when (kind == ExplicitLayout && size `mod` align /= 0) (bad l "layout requires explicit tail padding")
  pure (Plan (kind == RegisterLayout) (roundUp size align) align table)
  where
    roundUp n a = n + (-n) `mod` a
    add (end,a,m) (Pad at k) = do
      when (k <= 0 || end > 2147483647 - k) (bad at "invalid padding")
      pure (end+k,a,m)
    add state@(end,_,_) (Placed at n w pos) = do
      when (pos /= end) (bad at "layout gap or overlap: use explicit pad")
      when (pos > 2147483647 - width w) (bad at "layout too large")
      place at state n w (Just pos) RWField
    add state (Field n w off perm) = place l state n w off perm
    place at (end,a,m) n w off perm = do
      when (M.member n m) (bad at ("duplicate field " ++ n))
      checkWidth abi at w
      let k = width w
          pos = fromMaybe (roundUp end k) off
      when (pos < end || pos `mod` k /= 0) (bad at ("overlapping or misaligned field " ++ n))
      pure (pos+k,max a k,M.insert n (Info pos w perm) m)

dimensions :: Plans -> Shape -> (Int, Int)
dimensions _ (Cell w) = (width w,width w)
dimensions ps (Record n) = let t = ps M.! n in (bytes t,alignment t)

checkWidth :: ABI -> Line -> Width -> Result ()
checkWidth abi l w = when (w > native abi) (bad l "u64 requires RV64")

environment :: ABI -> [Decl] -> Result Env
environment abi ds = do
  let extensions = [i | Zicsr i <- ds]
  case extensions of
    _:l:_ -> bad l "duplicate extension zicsr"
    _ -> pure ()
  ps <- foldM declarePlan M.empty [(l,kind,n,fs) | Layout l kind n fs <- ds]
  syms <- foldM (declare ps) M.empty ds
  pure (Env abi (not (null extensions)) ps syms)
  where
    insert l n x m
      | M.member n m = bad l ("duplicate symbol " ++ n)
      | otherwise = pure (M.insert n x m)
    declarePlan m (l,kind,n,fs) = do
      when (n `elem` ["u8","u16","u32","u64","mut","none"]) (bad l "reserved layout name")
      t <- plan abi l kind fs
      insert l n t m
    findPlan ps l io n = case M.lookup n ps of
      Just t | deviceOnly t == io -> pure t
      _ -> bad l ((if io then "expected registers " else "expected struct ") ++ n)
    validate _ l (Cell w) = checkWidth abi l w
    validate ps l (Record n) = findPlan ps l False n >> pure ()
    -- Intent: the word contract describes calls that cross to the other
    -- compiler. A routine that stays inside this file keeps the ordinary
    -- signature rules, so a bridge can have private helpers.
    signatureOK boundary ps l (Sig args out) = do
      let types = args ++ maybe [] (:[]) out
      when (abi == FprRaw321 && any (/= UInt U64) types)
        (bad l "fpr-raw-321 only supports unboxed 64-bit integer signatures")
      when (boundary && abi `elem` [FprRaw32V1,FprRaw64V1] &&
            (null args || out == Nothing || length args > 8 || any (/= UInt (native abi)) types))
        (bad l "an extern or export under raw word v1 requires one to eight XLEN arguments and one XLEN result")
      forM_ types $ \ty -> case ty of
        UInt w -> checkWidth abi l w
        Ptr _ t -> validate ps l t
    declare ps m d = case d of
      Object l area n count t _ -> do
        validate ps l t
        let (size,_) = dimensions ps t
        when (toInteger count * toInteger size > 2147483647) (bad l "object too large")
        insert l n (DataPtr (Ptr (if area == RO then ReadOnly else Mutable) t)) m
      Device l n typ addr -> do
        t <- findPlan ps l True typ
        let end = addr + toInteger (bytes t)
        -- The two-instruction LUI/ADDI expansion must produce a positive
        -- address even with RV64 sign extension and signed-low carry.
        when (addr > 0x7ffff7ff || end > 0x80000000 || addr `mod` toInteger (alignment t) /= 0)
          (bad l "unaligned or unrepresentable device base")
        forM_ [ (p,b) | PeripheralBase p b <- M.elems m ] $ \(p,b) ->
          when (addr < b + toInteger (bytes (ps M.! p)) && b < end)
            (bad l "overlapping device ranges")
        insert l n (PeripheralBase typ addr) m
      Routine l Trap n sig _ -> do
        unless (sig == Sig [] Nothing && abi `elem` [LP64,ILP32]) (bad l "trap needs none -> none and a standard ABI")
        unless (any isCSR ds) (bad l "trap requires extension zicsr")
        insert l n Handler m
      Routine l kind n sig _ -> signatureOK (kind == Export) ps l sig >> insert l n (Procedure sig) m
      Extern l n sig -> signatureOK True ps l sig >> insert l n (Procedure sig) m
      _ -> pure m
    isCSR (Zicsr _) = True
    isCSR _ = False
