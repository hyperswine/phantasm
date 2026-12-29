module Phantasm (ABI(..), parseABI, View(..), compile, compileWithContract) where

import Phantasm.Check (check)
import Phantasm.Emit (render, View(..))
import Phantasm.Syntax (ABI(..), Decl(..), Kind(..), Sig(..), collectSource)
import Control.Monad (forM_, unless, when)
import Phantasm.Expand (expandMacros)
import Phantasm.Surface (parseSource)

compile :: ABI -> View -> FilePath -> String -> Either String String
compile abi = compileWithContract abi Nothing

-- Intent: match the compiler's versioned call shapes before emitting a bridge.
-- The compiler's independent .abirev keys its generated-code cache.
-- The contract comes with the path it was read from, so an error can
-- point at the contract line or the source line that disagrees.
compileWithContract :: ABI -> Maybe (FilePath, String) -> View -> FilePath -> String -> Either String String
compileWithContract abi manifest view path source = do
  surface <- parseSource path source
  concrete <- expandMacros surface
  decls <- collectSource concrete
  env <- check abi decls
  case manifest of
    Nothing -> pure ()
    Just (from, text) -> verifyContract abi decls from text
  pure (render view env decls)

-- Each row is `export NAME COUNT` (a compiler export, an extern here) or
-- `import NAME COUNT` (a compiler import, an export here). Every row and
-- every extern must have its partner. Other exports here may serve other
-- clients. Blank lines and CRLF line ends are accepted.
verifyContract :: ABI -> [Decl] -> FilePath -> String -> Either String ()
verifyContract abi decls from text = do
  let numbered = [(n, ws) | (n, ws@(_:_)) <- zip [1 :: Int ..] (map words (lines text))]
      at n msg = Left (" contract " ++ from ++ ":" ++ show n ++ ": " ++ msg)
      externs = [(n, (l, length args)) | Extern l n (Sig args _) <- decls]
      exports = [(n, length args) | Routine _ Export n (Sig args _) _ <- decls]
      count k = show k ++ (if k == 1 then " argument" else " arguments")
  unless (abi `elem` [FprRaw32V1,FprRaw64V1])
    (Left (" contract " ++ from ++ ": --contract needs --abi fpr-raw-rv32-v1 or fpr-raw-rv64-v1, not " ++ abiName abi))
  rows <- case numbered of
    [] -> Left (" contract " ++ from ++ ": the word ABI contract is empty")
    (n, header):rest -> do
      unless (map parseABI header == [Just abi])
        (at n ("the contract is for `" ++ unwords header ++ "`, but --abi is " ++ abiName abi))
      pure rest
  let row (n, [dir, name, k]) | dir `elem` ["export","import"], [(arity, "")] <- reads k = Right (n, dir, name, arity :: Int)
      row (n, _) = at n "expected `export NAME COUNT` or `import NAME COUNT`"
  parsed <- mapM row rows
  forM_ (zip [0 :: Int ..] parsed) $ \(i, (n, _, name, _)) ->
    when (name `elem` [m | (_, _, m, _) <- take i parsed]) (at n ("`" ++ name ++ "` is listed twice"))
  forM_ parsed $ \(n, dir, name, arity) -> case dir of
    "export" -> case lookup name externs of
      Just (_, k) | k == arity -> pure ()
                  | otherwise -> at n ("the compiler exports `" ++ name ++ "` with " ++ count arity ++ ", but the extern here takes " ++ show k)
      Nothing | name `elem` map fst exports -> at n ("the compiler exports `" ++ name ++ "`, but this file exports it too. Declare it with extern")
              | otherwise -> at n ("the compiler exports `" ++ name ++ "`, but this file has no `extern " ++ name ++ "`")
    _ -> case lookup name exports of
      Just k | k == arity -> pure ()
             | otherwise -> at n ("the compiler imports `" ++ name ++ "` with " ++ count arity ++ ", but the export here takes " ++ show k)
      Nothing | name `elem` map fst externs -> at n ("the compiler imports `" ++ name ++ "`, but this file declares it extern. Define and export it")
              | otherwise -> at n ("the compiler imports `" ++ name ++ "`, but this file has no `export " ++ name ++ "`")
  forM_ externs $ \(name, (l, _)) ->
    unless (name `elem` [m | (_, "export", m, _) <- parsed])
      (Left (show l ++ ": extern `" ++ name ++ "` is not exported by the contract " ++ from))

abiName :: ABI -> String
abiName LP64 = "lp64"
abiName ILP32 = "ilp32"
abiName FprRaw321 = "fpr-raw-321"
abiName FprRaw32V1 = "fpr-raw-rv32-v1"
abiName FprRaw64V1 = "fpr-raw-rv64-v1"

parseABI :: String -> Maybe ABI
parseABI "lp64" = Just LP64
parseABI "ilp32" = Just ILP32
parseABI "fpr-raw-321" = Just FprRaw321
parseABI "fpr-raw-rv32-v1" = Just FprRaw32V1
parseABI "fpr-raw-rv64-v1" = Just FprRaw64V1
parseABI _ = Nothing
