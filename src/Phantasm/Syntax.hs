module Phantasm.Syntax where

import Control.Monad (unless, void, when)
import Data.Char (toLower, digitToInt, isAscii, isAlphaNum, isLetter, ord)
import Data.Functor (($>))
import Text.Parsec hiding (Line)
import Text.Parsec.String (Parser)

type Name = String
type Reg = String

-- Keep the invocation chain on each expanded instruction, including
-- labels. A definition line alone is not a unique relocation anchor.
data Frame = Frame Name Int Int [String] deriving (Eq,Show)
data Line = Source Int [Frame] deriving Eq

instance Show Line where
  show (Source n []) = show n
  show (Source n fs) = concat [show site ++ ": in " ++ macro ++ "#" ++ show k ++ " -> line " | Frame macro site k _ <- fs] ++ show n

anchorId :: Line -> String
anchorId (Source n fs) = show n ++ concat ["_" ++ show i | Frame _ _ i _ <- fs]
data ABI = LP64 | ILP32 | FprRaw321 | FprRaw32V1 | FprRaw64V1 deriving (Eq, Show)
data Width = U8 | U16 | U32 | U64 deriving (Eq, Ord, Show)
data Shape = Cell Width | Record Name deriving (Eq, Show)
data Region = ReadOnly | Mutable | IORegion deriving (Eq, Show)
data Ty = UInt Width | Ptr Region Shape deriving (Eq, Show)
data Sig = Sig [Ty] (Maybe Ty) deriving (Eq,Show)
data Section = RO | RW | BSS deriving (Eq, Show, Ord)
data Init = Bytes [Int] | Scalar Integer | Reserve deriving Show
data Access = ROField | WOField | RWField deriving (Eq,Show)
data LayoutKind = StructLayout | RegisterLayout | ExplicitLayout deriving (Eq,Show)
data Field = Field Name Width (Maybe Int) Access
           | Placed Line Name Width Int | Pad Line Int deriving Show
data Kind = Local | Export | Trap deriving (Eq,Show)
data Decl = Object Line Section Name Int Shape Init
          | Layout Line LayoutKind Name [Field]
          | Device Line Name Name Integer
          | Zicsr Line
          | Extern Line Name Sig
          | Routine Line Kind Name Sig [(Line, Op)] deriving Show
data Load = Lb | Lbu | Lh | Lhu | Lw | Lwu | Ld deriving (Eq,Show,Enum,Bounded)
data Store = Sb | Sh | Sw | Sd deriving (Eq,Show,Enum,Bounded)
data ImmOp = Addi | Andi | Ori | Xori | Slti | Sltiu | Slli | Srli | Srai
           | Addiw | Slliw | Srliw | Sraiw deriving (Eq,Show,Enum,Bounded)
data BinOp = Add | Sub | And | Or | Xor | Sll | Srl | Sra | Slt | Sltu
           | Addw | Subw | Sllw | Srlw | Sraw deriving (Eq,Show,Enum,Bounded)
data BranchOp = Beq | Bne | Blt | Bge | Bltu | Bgeu deriving (Eq,Show,Enum,Bounded)
data Offset = At Int | Member Name Name deriving Show
data Space = Memory | MMIO deriving (Eq,Show)
data Op = Label Name | Immediate ImmOp Reg Reg Int | Binary BinOp Reg Reg Reg
        | Lui Reg Integer | ReadMem Space Load Reg Offset Reg
        | WriteMem Space Store Offset Reg Reg | Fence
        | Branch BranchOp Reg Reg Name | Jump Name
        | Address Reg Name | DeviceBase Reg Name | Call Name | Ret
        | Mask Reg | Restore Reg | ReadCSR Reg Name | WritePC Reg | Mret deriving Show

native :: ABI -> Width
native ILP32 = U32
native FprRaw32V1 = U32
native _ = U64

width :: Width -> Int
width U8 = 1
width U16 = 2
width U32 = 4
width U64 = 8

opSize :: Op -> Int
opSize (Label _) = 0
opSize (Address _ _) = 8
opSize (DeviceBase _ _) = 8
opSize (Call _) = 8
opSize (Mask _) = 8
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

scalar :: Parser Width
scalar = choice [keyword "u8" $> U8, keyword "u16" $> U16, keyword "u32" $> U32, keyword "u64" $> U64]

shape :: Parser Shape
shape = (Cell <$> scalar) <|> (Record <$> name)

valueType :: Parser Ty
valueType = (symbol "*" *> (Ptr <$> option ReadOnly (keyword "mut" $> Mutable) <*> shape)) <|> (UInt <$> scalar)

-- Keep register assignments explicit at the boundary. Sig represents
-- precisely the supported contiguous argument prefix and optional a0.
entrySignature :: Parser Sig
entrySignature = do
  args <- bindingsFor argumentRegs
  symbol "->"
  out <- bindingsFor ["a0"]
  pure (Sig args (case out of { [t] -> Just t; _ -> Nothing }))
  where
    bindingsFor rs = do
      pairs <- between (symbol "(") (symbol ")") (pair `sepBy` symbol ",")
      unless (map fst pairs == take (length pairs) rs)
        (fail "invalid entry register order or count")
      pure (map snd pairs)
    pair = (,) <$> reg <* symbol ":" <*> valueType

binding :: Reg -> Parser Ty
binding expected = do
  ty <- valueType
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

data Statement = Contract Kind Name Sig | EntryLabel Name | Section (Maybe Section) | External Name Sig
               | Function Kind Name Sig | Storage Name Int Shape
               | Registers LayoutKind Name [Field] | Peripheral Name Name Integer | Extension
               | Define Name | Initialize Name Init | Instruction Op

statement :: Parser Statement
statement = choice
  [ keyword "section" *> (Section <$> choice [keyword "text" $> Nothing,
      keyword "rodata" $> Just RO, keyword "data" $> Just RW, keyword "bss" $> Just BSS])
  , keyword "extension" *> keyword "zicsr" $> Extension
  , keyword "struct" *> layout StructLayout
  , keyword "registers" *> layout RegisterLayout
  , keyword "device" *> (Peripheral <$> name <* symbol ":" <*> name <* symbol "=" <*> number)
  , keyword "trap" *> (Function Trap <$> name <* symbol ":" <*> signature)
  , keyword "extern" *> (External <$> name <* symbol ":" <*> signature)
  , keyword "export" *> (Function Export <$> name <* symbol ":" <*> signature)
  , try (lookAhead (name *> oneOf ":=")) *> declaration
  ]
  where
    layout kind = Registers kind <$> name <* symbol "="
      <*> between (symbol "{") (symbol "}") (field (kind == RegisterLayout) `sepBy1` symbol ",")
    field io = do
      n <- name <* symbol ":"
      w <- scalar
      off <- optionMaybe (symbol "@" *> number)
      when (maybe False (> 2147483647) off) (fail "field offset too large")
      perm <- if io then choice [keyword "ro" $> ROField, keyword "wo" $> WOField,
                                 keyword "rw" $> RWField] else pure RWField
      pure (Field n w (fromInteger <$> off) perm)
    declaration = do
      n <- name
      (symbol ":" *> (storage n <|> Function Local n <$> signature))
        <|> (symbol "=" *> ((Initialize n <$> initializer) <|> pure (Define n)))
    storage n = do
      size <- option 1 (keyword "array" *> number)
      when (size == 0 || size > 2147483647) (fail "invalid array size")
      w <- try (shape <* lookAhead (void (oneOf "#\r") <|> eof))
      pure (Storage n (fromInteger size) w)
    initializer = (Bytes <$> literal) <|> (keyword "reserve" $> Reserve) <|> (Scalar <$> number)

mnemonic :: Show a => a -> String
mnemonic = map toLower . show

opcode :: (Bounded a, Enum a, Show a) => Parser a
opcode = choice [keyword (mnemonic k) $> k | k <- [minBound..maxBound]]

collectSource :: [(Line,Statement)] -> Either String [Decl]
collectSource = collect Nothing
  where
    bad i msg = Left (show i ++ ": " ++ msg)
    collect _ [] = Right []
    collect _ ((_,Section sec):xs) = collect (Just sec) xs
    collect sec ((i@(Source _ fs),Contract kind n sig):(j@(Source _ gs),EntryLabel d):xs)
      | n == d && fs == gs = collect sec ((i,Function kind n sig):(j,Define d):xs)
    collect _ ((i,Contract _ n _):_) = bad i ("expected matching entry label " ++ n ++ ": in the same expansion")
    collect _ ((i,EntryLabel n):_) = stray i n
    collect sec ((i,x):xs) = case (sec,x,xs) of
      (_,Registers io n fs,_) -> (Layout i io n fs :) <$> collect sec xs
      (_,Peripheral n rec addr,_) -> (Device i n rec addr :) <$> collect sec xs
      (_,Extension,_) -> (Zicsr i :) <$> collect sec xs
      (Just Nothing,External n sig,_) -> (Extern i n sig :) <$> collect sec xs
      (Just Nothing,Function pub n sig,(_,Define d):ys) | d == n -> do
        let (body,zs) = span isOp ys
        when (null body) $ case zs of
          (j,EntryLabel e):_ -> stray j e
          _ -> bad i ("empty routine " ++ n)
        (Routine i pub n sig [(l,o) | (l,Instruction o) <- body] :) <$> collect sec zs
      (Just (Just area),Storage n size w,(_,Initialize d val):ys) | n == d -> do
        case (area,val) of
          (BSS,Reserve) -> pure ()
          (BSS,_) -> bad i "bss requires reserve"
          (_,Bytes bs) | w == Cell U8 && length bs == size -> pure ()
                       | otherwise -> bad i ("expected " ++ show size ++ " " ++ show w ++
                                             " elements, got " ++ show (length bs) ++ " bytes")
          (_,Scalar v) | Cell k <- w, size == 1 && v < 2^(8 * width k) -> pure ()
          _ -> bad i "initializer does not fit the declared storage"
        (Object i area n size w val :) <$> collect sec ys
      _ -> bad i "expected a declaration and matching definition in the correct section"
    -- Usually a branch label that lost its dot.
    stray i n = bad i ("missing entry contract for " ++ n ++ " (a branch label is written ." ++ n ++ ":)")
    isOp (_,Instruction _) = True
    isOp _ = False
