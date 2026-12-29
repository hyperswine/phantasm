-- Intent: expand into the existing checker input, never directly into assembly.
-- Every use has its own label namespace, including nested uses on the same line.
module Phantasm.Expand (expandMacros) where

import Control.Monad (foldM, unless, when)
import Data.Graph (SCC(..), stronglyConnComp)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Phantasm.Syntax
import Phantasm.Surface
import Phantasm.Layout (Result, bad)

showArg :: Arg -> String
showArg (WordArg n) = n
showArg (Shadowed n) = n
showArg (PrivateLabel n) = '.':n
showArg (Literal n) = show n
showArg (TypeValue (Cell w)) = mnemonic w
showArg (TypeValue (Record n)) = n

data Budget = Budget !Int !Int

expandMacros :: Surface -> Result [(Line,Statement)]
expandMacros (Surface macros items) = do
  let graph = [(i,n,[k | (_,Apply k _) <- body]) | (n,Macro i _ body) <- M.toList macros]
  case [is | CyclicSCC is <- stronglyConnComp graph] of
    (i:_):_ -> bad (Source i []) "recursive macro expansion"
    _ -> pure ()
  -- Unused templates are rejected rather than type-checked in isolation.
  -- Parameters have no values until a call supplies them, and a dummy
  -- register contract would either invent types or reject a valid template.
  -- The checker still verifies only the expanded program.
  let used = close (S.fromList (concatMap itemCalls items))
      close seen = let next = S.union seen (S.fromList
                         [k | n <- S.toList seen, Just (Macro _ _ body) <- [M.lookup n macros]
                            , (_,Apply k _) <- body])
                   in if next == seen then seen else close next
  case [(i,n) | (n,Macro i _ _) <- M.toList macros, S.notMember n used] of
    (i,n):_ -> bad (Source i []) ("unused macro " ++ n)
    [] -> pure ()
  (_,rev) <- foldM top (Budget 0 0,[]) items
  pure (reverse rev)
  where
    itemCalls (_,Body (Apply n _)) = [n]
    itemCalls (_,Explicit _ body) = [n | (_,Apply n _) <- body]
    itemCalls _ = []
    empty = Scope M.empty "" (Source 0 [])
    top (b,acc) (i,Plain x) = Right (b,(Source i [],x):acc)
    top state (i,Body x) = walk code empty [] state (i,x)
    top (b,acc) (i,Explicit n body) = do
      (next,fs) <- foldM (walk field empty []) (b,[]) body
      pure (next,(Source i [],Registers ExplicitLayout n (reverse fs)):acc)
    code l (Left stmt) = Right (l,stmt)
    code l _ = bad l "field or pad outside layout"
    field _ (Right x) = Right x
    field l _ = bad l "instruction inside layout"
    walk :: (Line -> Either Statement Field -> Result a) -> Scope -> [Frame]
         -> (Budget,[a]) -> (Int,Node) -> Result (Budget,[a])
    walk emit scope frames (Budget serial count,acc) (i,node) = do
      let loc = Source i frames
          eval e = either (bad loc) Right (run (scope {site = loc}) e)
          charge = count + if null frames then 0 else 1
          output x = do
            row <- emit loc x
            pure (Budget serial charge,row:acc)
      when (charge > 65536) (bad loc "macro expansion limit exceeded")
      case node of
        Boundary e -> eval e >>= output . Left
        Code e -> eval e >>= output . Left . Instruction
        MemberDef e -> eval e >>= output . Right
        Apply n args -> do
          when (length frames >= 32) (bad loc "macro nesting limit exceeded")
          Macro _ names body <- maybe (bad loc ("unknown macro " ++ n)) Right (M.lookup n macros)
          values <- mapM eval args
          unless (length names == length values) (bad loc "wrong number of macro arguments")
          let k = serial + 1
              -- '$' cannot occur in a source identifier.
              child = Scope (M.fromList (zip names values)) ("m$" ++ show k ++ "_") loc
          foldM (walk emit child (frames ++ [Frame n i k (map showArg values)])) (Budget k charge,acc) body
