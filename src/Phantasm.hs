module Phantasm (ABI(..), parseABI, View(..), compile, compileWithContract) where

import Phantasm.Check (check)
import Phantasm.Emit (render, View(..))
import Phantasm.Syntax (ABI(..), Decl(..), Kind(..), Sig(..), collectSource)
import Control.Monad (unless)
import Data.List (nub)
import Phantasm.Expand (expandMacros)
import Phantasm.Surface (parseSource)

compile :: ABI -> View -> FilePath -> String -> Either String String
compile abi = compileWithContract abi Nothing

-- Intent: match the compiler's versioned call shapes before emitting a bridge.
-- The compiler's independent .abirev keys its generated-code cache.
compileWithContract :: ABI -> Maybe String -> View -> FilePath -> String -> Either String String
compileWithContract abi manifest view path source = do
  surface <- parseSource path source
  concrete <- expandMacros surface
  decls <- collectSource concrete
  env <- check abi decls
  case manifest of
    Nothing -> pure ()
    Just text -> verifyContract abi decls text
  pure (render view env decls)

verifyContract :: ABI -> [Decl] -> String -> Either String ()
verifyContract abi decls text = do
  (profile, rows) <- case lines text of
    p:rs@(_:_) -> Right (p, map words rs)
    _ -> Left "empty word ABI contract"
  unless (abi `elem` [FprRaw32V1,FprRaw64V1] && parseABI profile == Just abi)
    (Left "word ABI profile mismatch")
  let external = [[ "export", n, show (length args)] | Extern _ n (Sig args _) <- decls]
      provided = [[ "import", n, show (length args)] | Routine _ Export n (Sig args _) _ <- decls]
      names = [n | [_,n,_] <- rows]
  unless (length (nub names) == length rows && all (\r -> r `elem` (external ++ provided)) rows
          && all (`elem` rows) external)
    (Left "word ABI symbol, direction or arity mismatch")

parseABI :: String -> Maybe ABI
parseABI "lp64" = Just LP64
parseABI "ilp32" = Just ILP32
parseABI "fpr-raw-321" = Just FprRaw321
parseABI "fpr-raw-rv32-v1" = Just FprRaw32V1
parseABI "fpr-raw-rv64-v1" = Just FprRaw64V1
parseABI _ = Nothing
