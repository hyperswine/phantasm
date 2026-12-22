module Phantasm.Syntax where

import Control.Monad (unless, void, when)
import Data.Char (digitToInt, isAscii, isAlphaNum, isLetter, ord)
import Data.Functor (($>))
import Text.Parsec hiding (Line)
import Text.Parsec.Pos (newPos)
import Text.Parsec.String (Parser)

type Name = String
type Reg = String
type Line = Int
data ABI = LP64 | FprRaw321 deriving (Eq, Show)
data Width = U8 | U32 | U64 deriving (Eq, Show)
data Ty = UInt Width | Ptr Width deriving (Eq, Show)
data Sig = Sig [Ty] (Maybe Ty) deriving Show
data Section = RO | RW | BSS deriving (Eq, Show, Ord)
data Init = Bytes [Int] | Scalar Integer | Reserve deriving Show
data Decl = Object Line Section Name Int Width Init
          | Extern Line Name Sig
          | Routine Line Bool Name Sig [(Line, Op)] deriving Show
data Load = Lbu | Lw | Lwu | Ld deriving (Eq, Show)
data ImmOp = Andi | Slli | Srli deriving Show
data Op = Label Name | Addi Reg Reg Int | ReadMem Load Reg Int Reg
        | Add Reg Reg Reg | BitOp ImmOp Reg Reg Int
        | Save Int Reg | Beq Reg Reg Name | Jump Name
        | Address Reg Name | Call Name | Ret deriving Show

width :: Width -> Int
width U8 = 1
width U32 = 4
width U64 = 8

opSize :: Op -> Int
opSize (Label _) = 0
opSize (Address _ _) = 8
opSize (Call _) = 8
opSize _ = 4

argumentRegs, savedRegs, temps :: [Reg]
argumentRegs = ["a" ++ show i | i <- [0..7::Int]]
savedRegs = ["s" ++ show i | i <- [0..11::Int]]
temps = ["t" ++ show i | i <- [0..6::Int]]

horizontal :: Parser ()
horizontal = skipMany (oneOf " \t")

lexeme :: Parser a -> Parser a
lexeme p = p <* horizontal

symbol :: String -> Parser ()
symbol = void . lexeme . string

identChar :: Parser Char
identChar = satisfy (\c -> isAscii c && (isAlphaNum c || c == '_'))

keyword :: String -> Parser ()
keyword w = lexeme (try (string w <* notFollowedBy identChar)) $> ()

name :: Parser Name
name = lexeme ((:) <$> satisfy (\c -> isAscii c && (isLetter c || c == '_')) <*> many identChar)
       <?> "name"

reg :: Parser Reg
reg = do
  r <- name
  unless (elem r (["zero","ra","sp"] ++ savedRegs ++ argumentRegs ++ temps))
    (fail ("unknown or reserved register " ++ r))
  pure r

number :: Parser Integer
number = lexeme (hex <|> (read <$> many1 digit))
  where hex = do
          _ <- try (string "0x")
          ds <- many1 hexDigit
          pure (foldl (\n c -> 16 * n + toInteger (digitToInt c)) 0 ds)

immediate :: Parser Int
immediate = do
  sign <- option id (char '-' $> negate)
  n <- sign <$> number
  when (n < -2048 || n > 2047) (fail "expected a signed 12-bit immediate (-2048..2047)")
  pure (fromInteger n)

scalar :: Parser Width
scalar = choice [keyword "u8" $> U8, keyword "u32" $> U32, keyword "u64" $> U64]

binding :: Reg -> Parser Ty
binding expected = do
  ty <- (symbol "*" *> (Ptr <$> scalar)) <|> (UInt <$> scalar)
  r <- option expected (symbol "@" *> reg)
  when (r /= expected) (fail ("expected " ++ expected ++ " for this ABI binding"))
  pure ty

signature :: Parser Sig
signature = do
  args <- (keyword "none" $> []) <|> argsFrom argumentRegs
  symbol "->"
  result <- (keyword "none" $> Nothing) <|> (Just <$> binding "a0")
  pure (Sig args result)
  where
    argsFrom [] = fail "at most eight register arguments are supported"
    argsFrom (r:rs) = (:) <$> binding r <*> option [] (symbol "," *> argsFrom rs)

literal :: Parser [Int]
literal = lexeme (string "b\"" *> many byte <* char '"')
  where
    byte = ord <$> (satisfy (\c -> c >= ' ' && c <= '~' && notElem c "\"\\")
                  <|> (char '\\' *> choice [char '0' $> '\0', char 'n' $> '\n',
                                             char '"' $> '"', char '\\' $> '\\']))

data Statement = Section (Maybe Section) | External Name Sig
               | Function Bool Name Sig | Storage Name Int Width
               | Define Name | Initialize Name Init | Instruction Op

statement :: Parser Statement
statement = choice
  [ keyword "section" *> (Section <$> choice [keyword "text" $> Nothing,
      keyword "rodata" $> Just RO, keyword "data" $> Just RW, keyword "bss" $> Just BSS])
  , keyword "extern" *> (External <$> name <* symbol ":" <*> signature)
  , keyword "export" *> (Function True <$> name <* symbol ":" <*> signature)
  , try (lookAhead (name *> oneOf ":=")) *> declaration
  , Instruction <$> instruction ]
  where
    declaration = do
      n <- name
      (symbol ":" *> (storage n <|> Function False n <$> signature))
        <|> (symbol "=" *> ((Initialize n <$> initializer) <|> pure (Define n)))
    storage n = do
      size <- option 1 (keyword "array" *> number)
      when (size == 0 || size > 2147483647) (fail "invalid array size")
      w <- try (scalar <* lookAhead (void (oneOf "#\r") <|> eof))
      pure (Storage n (fromInteger size) w)
    initializer = (Bytes <$> literal) <|> (keyword "reserve" $> Reserve) <|> (Scalar <$> number)

instruction :: Parser Op
instruction = choice
  [ Label <$> local <* symbol ":"
  , keyword "addi" *> (Addi <$> reg <* symbol "<-" <*> reg <* comma <*> immediate)
  , keyword "add" *> (Add <$> reg <* symbol "<-" <*> reg <* comma <*> reg)
  , do k <- choice [keyword "andi" $> Andi, keyword "slli" $> Slli, keyword "srli" $> Srli]
       d <- reg <* symbol "<-"
       r <- reg <* comma
       n <- immediate
       case k of
         Andi -> pure ()
         _ -> when (n < 0 || n > 63) (fail "RV64 shift must be in 0..63")
       pure (BitOp k d r n)
  , do k <- choice [keyword "lbu" $> Lbu, keyword "lwu" $> Lwu,
                    keyword "lw" $> Lw, keyword "ld" $> Ld]
       ReadMem k <$> reg <* symbol "<-" <*> immediate <*> brackets reg
  , keyword "sd" *> (Save <$> immediate <* brackets (keyword "sp") <* symbol "<-" <*> reg)
  , keyword "beq" *> (Beq <$> reg <* comma <*> reg <* comma <*> local)
  , keyword "jal" *> keyword "zero" *> comma *> (Jump <$> local)
  , keyword "pseudo" *> choice
      [ keyword "lla" *> (Address <$> reg <* symbol "<-" <* symbol "&" <*> name)
      , keyword "call" *> (Call <$> name), keyword "ret" $> Ret ] ]
  where
    local = char '.' *> name
    comma = symbol ","
    brackets = between (symbol "[") (symbol "]")

parseSource :: FilePath -> String -> Either String [Decl]
parseSource file input = do
  statements <- mapM oneLine (zip [1..] (lines input))
  collect Nothing (concat statements)
  where
    oneLine (i,s) = case parse (lineParser i) file s of
      Left e -> Left (show i ++ ":" ++ show (sourceColumn (errorPos e)) ++ ": " ++ unwords (drop 1 (lines (show e))))
      Right x -> Right x
    lineParser i = do
      setPosition (newPos file i 1)
      horizontal
      x <- option [] ((\a -> [(i,a)]) <$> statement)
      optional (char '#' *> many (noneOf "\r"))
      optional (char '\r')
      eof
      pure x
    bad i msg = Left (show i ++ ": " ++ msg)
    collect _ [] = Right []
    collect _ ((_,Section sec):xs) = collect (Just sec) xs
    collect sec ((i,x):xs) = case (sec,x,xs) of
      (Just Nothing,External n sig,_) -> (Extern i n sig :) <$> collect sec xs
      (Just Nothing,Function pub n sig,(_,Define d):ys) | d == n -> do
        let (body,zs) = span isOp ys
        when (null body) (bad i ("empty routine " ++ n))
        (Routine i pub n sig [(l,o) | (l,Instruction o) <- body] :) <$> collect sec zs
      (Just (Just area),Storage n size w,(_,Initialize d val):ys) | n == d -> do
        case (area,val) of
          (BSS,Reserve) -> pure ()
          (BSS,_) -> bad i "bss requires reserve"
          (_,Bytes bs) | w == U8 && length bs == size -> pure ()
                       | otherwise -> bad i ("expected " ++ show size ++ " " ++ show w ++
                                             " elements, got " ++ show (length bs) ++ " bytes")
          (_,Scalar v) | size == 1 && v < 2^(8 * width w) -> pure ()
          _ -> bad i "initializer does not fit the declared storage"
        (Object i area n size w val :) <$> collect sec ys
      _ -> bad i "expected a declaration and matching definition in the correct section"
    isOp (_,Instruction _) = True
    isOp _ = False
