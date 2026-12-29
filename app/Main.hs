module Main (main) where

import Phantasm
import System.Environment (getArgs)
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
    [cmd,"--abi",profile,"--contract",manifest,file] -> do
      contract <- readFile manifest
      run cmd profile (Just contract) file
    _ -> die usage

run :: String -> String -> Maybe String -> FilePath -> IO ()
run cmd profile contract file
  | cmd `elem` ["check","emit","listing"] = do
      abi <- maybe (die usage) pure (parseABI profile)
      src <- if file == "-" then getContents else readFile file
      case compileWithContract abi contract (if cmd == "listing" then Listing else Assembly) file src of
        Left err -> die (file ++ ":" ++ err)
        Right output | cmd == "check" -> putStrLn (file ++ ": OK")
                     | otherwise -> putStr output
  | otherwise = die usage
