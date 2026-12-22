module Phantasm (ABI(..), parseABI, View(..), compile) where

import Phantasm.Check (check)
import Phantasm.Emit (render, View(..))
import Phantasm.Syntax (ABI(..), parseSource)

compile :: ABI -> View -> FilePath -> String -> Either String String
compile abi view path source = do
  decls <- parseSource path source
  env <- check abi decls
  pure (render view env decls)

parseABI :: String -> Maybe ABI
parseABI "lp64" = Just LP64
parseABI "ilp32" = Just ILP32
parseABI "fpr-raw-321" = Just FprRaw321
parseABI _ = Nothing
