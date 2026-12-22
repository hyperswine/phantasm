module Phantasm (ABI(..), View(..), compile) where

import Phantasm.Check (check)
import Phantasm.Emit (render, View(..))
import Phantasm.Syntax (ABI(..), parseSource)

compile :: ABI -> View -> FilePath -> String -> Either String String
compile abi view path source = do
  decls <- parseSource path source
  env <- check abi decls
  pure (render view env decls)
