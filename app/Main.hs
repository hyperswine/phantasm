module Main (main) where

import Phantasm
import System.Environment (getArgs)
import System.Exit (die)

usage :: String
usage = "usage: phantasm (check|emit|listing) --abi (lp64|ilp32|fpr-raw-321) FILE.ph"

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--help"] -> putStrLn usage
    ["--version"] -> putStrLn "phantasm 0.1.0.0"
    [cmd,"--abi",profile,file] | elem cmd ["check","emit","listing"] -> do
      abi <- case profile of
        "ilp32" -> pure ILP32
        "lp64" -> pure LP64
        "fpr-raw-321" -> pure FprRaw321
        _ -> die usage
      src <- readFile file
      case compile abi (if cmd == "listing" then Listing else Assembly) file src of
        Left err -> die (file ++ ":" ++ err)
        Right output | cmd == "check" -> putStrLn (file ++ ": OK")
                     | otherwise -> putStr output
    _ -> die usage
