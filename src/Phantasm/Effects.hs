-- Intent: report inclusive, syntactic effects, even on conditional paths.
-- The verifier, not this summary, establishes stack balance at every join.
module Phantasm.Effects (summaries) where

import Data.List (intercalate)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Phantasm.Check (loadWidths, storeWidth)
import Phantasm.Layout
import Phantasm.Syntax

summaries :: Env -> [(Line,Op)] -> [String]
summaries env body = map describe (M.toAscList groups)
  where
    groups = M.fromListWith (++) [(k,[(n,i,args,op)]) | (Source _ fs,op) <- body, Frame n i k args <- fs]
    describe (k,rows@((n,i,args,_):_)) =
      let ops = [o | (_,_,_,o) <- reverse rows]
          (rs,ws,ms) = unzip3 (map effects ops)
          list xs = case S.toAscList (S.fromList (concat xs)) of
            [] -> "-"
            names -> intercalate "," names
          stack = [show v | Immediate Addi "sp" "sp" v <- ops]
          size = sum (map opSize ops)
      in "  macro " ++ n ++ "#" ++ show k ++ " line " ++ show i
         ++ " args=[" ++ unwords args ++ "] reads=" ++ list (map (filter (/= "zero")) rs)
         ++ " writes=" ++ list ws ++ " memory=" ++ list ms
         ++ " stack-adjustments=[" ++ intercalate "," stack ++ "] bytes=" ++ show size
         ++ " instructions=" ++ show (size `div` 4)
    describe _ = ""
    memory space k mode w = show space ++ ":" ++ mnemonic k ++ ":" ++ mode ++ show (width w)
    effects op = case op of
      Label _ -> none
      Immediate _ d a _ -> ([a],[d],[])
      Binary _ d a b -> ([a,b],[d],[])
      Lui d _ -> ([],[d],[])
      ReadMem space k d _ a -> ([a],[d],[memory space k "read" (fst (loadWidths (native (profile env)) k))])
      WriteMem space k _ a b -> ([a,b],[],[memory space k "write" (storeWidth k)])
      Fence -> ([],[],["fence"])
      Branch _ a b _ -> ([a,b],[],[])
      Jump _ -> none
      DeviceBase d _ -> ([],[d],[])
      Address d _ -> ([],[d],[])
      Call n -> let args = case M.lookup n (symbols env) of
                      Just (Procedure (Sig ts _)) -> take (length ts) argumentRegs
                      _ -> []
                in (args,"ra":argumentRegs ++ temps,["call:" ++ n])
      Ret -> (["ra"],[],[])
      Mask d -> (["mstatus"],[d,"mstatus"],[])
      Restore r -> ([r,"mstatus"],["mstatus"],[])
      ReadCSR d n -> ([n],[d],[])
      WritePC r -> ([r],["mepc"],[])
      Mret -> (["mepc","mstatus"],["mstatus"],[])
    none = ([],[],[])
