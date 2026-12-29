module Main (main) where

import Phantasm
import System.Environment (getArgs)
import Control.Exception (IOException, try)
import System.Exit (die)

usage :: String
usage = "usage: phantasm (check|emit|listing) --abi (lp64|ilp32|fpr-raw-321|fpr-raw-rv32-v1|fpr-raw-rv64-v1) [--contract FILE.wordabi] (FILE.ph|-)"

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--help"] -> putStrLn usage
    ["--version"] -> putStrLn "phantasm 0.1.0.0"
    [cmd,"--abi",profile,file] -> run cmd profile Nothing file
    [cmd,"--abi",profile,"--contract",manifest,file] -> run cmd profile (Just manifest) file
    _ -> die usage

-- Intent: settle the command and the ABI before opening any file, so a
-- mistyped command gets the usage line and a missing file is named plainly.
run :: String -> String -> Maybe FilePath -> FilePath -> IO ()
run cmd profile manifest file
  | cmd `elem` ["check","emit","listing"] = do
      abi <- maybe (die usage) pure (parseABI profile)
      contract <- traverse (\path -> (,) path <$> load "contract" path) manifest
      src <- if file == "-" then getContents else load "source" file
      case compileWithContract abi contract (if cmd == "listing" then Listing else Assembly) file src of
        Left err -> die (file ++ ":" ++ err)
        Right output | cmd == "check" -> putStrLn (file ++ ": OK")
                     | otherwise -> putStr output
  | otherwise = die usage

load :: String -> FilePath -> IO String
load what path = do
  text <- try (readFile path >>= \t -> length t `seq` pure t) :: IO (Either IOException String)
  either (const (die ("phantasm: cannot read the " ++ what ++ " file " ++ path))) pure text
