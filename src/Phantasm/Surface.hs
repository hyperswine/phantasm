-- Intent: parse operand slots once. A template builds typed Op/Field nodes
-- from bindings. No argument is ever spliced into assembler or parsed twice.
module Phantasm.Surface where

import Control.Monad (foldM, unless, when)
import Control.Applicative ((<|>))
import Data.Char (isSpace)
import Data.Functor (($>))
import Data.Either (isRight, rights)
import Data.Functor.Compose
import qualified Data.Set as S
import qualified Data.Map.Strict as M
import Phantasm.Syntax
import Text.Parsec hiding (Line, label, labels, (<|>))
import Text.Parsec.Pos (newPos)
import Text.Parsec.String (Parser)

data Sort = RegArg | Ident | Val | TypeArg | Instr | LoadArg | StoreArg | BinaryArg | ImmArg | BranchArg
  deriving (Eq,Show)
-- PrivateLabel is a label of the calling macro, already renamed. Shadowed is
-- a bare name that is also such a label: fine as a field or symbol, but as a
-- label it could silently reach a different one in the routine.
data Arg = WordArg String | PrivateLabel String | Shadowed String | Literal Integer | TypeValue Shape
  deriving Show
type Params = M.Map Name Sort
type Signatures = M.Map Name [Sort]
data Scope = Scope { bindings :: M.Map Name Arg, prefix :: String, site :: Line }

-- A typed syntax constructor, with name resolution deferred until expansion.
type Expr = Compose ((->) Scope) (Either String)
type Form = Compose Parser Expr
data Node = Boundary (Expr Statement) | Code (Expr Op) | MemberDef (Expr Field) | Apply Name [Expr Arg]
data Macro = Macro Int [Name] [(Int,Node)]
data Item = Plain Statement | Body Node | Explicit Name [(Int,Node)]
data Surface = Surface (M.Map Name Macro) [(Int,Item)]

fixed :: Parser a -> Form a
fixed p = Compose (pure <$> p)

resolve :: (Scope -> Either String a) -> Expr a
resolve = Compose

run :: Scope -> Expr a -> Either String a
run env e = getCompose e env

quoted :: Parser Name
quoted = char '\'' *> name

-- The spelling of each kind in source, for signatures and messages.
kindNames :: [(String,Sort)]
kindNames = [("Reg",RegArg),("Ident",Ident),("Val",Val),("Type",TypeArg),("Instr",Instr),("Load",LoadArg),
             ("Store",StoreArg),("Binary",BinaryArg),("Imm",ImmArg),("Branch",BranchArg)]

kindName :: Sort -> String
kindName k = concat [s | (s,v) <- kindNames, v == k]

instrSorts :: [Sort]
instrSorts = [LoadArg,StoreArg,BinaryArg,ImmArg,BranchArg]

compatible :: Sort -> Sort -> Bool
compatible want got = want == got || (want == Instr && got `elem` instrSorts)

parameter :: Params -> Sort -> (Arg -> Either String a) -> Form a
parameter ps want f = Compose $ do
  n <- quoted
  case M.lookup n ps of
    Nothing -> fail ("unknown parameter '" ++ n)
    Just got -> unless (compatible want got || (got == Instr && want `elem` instrSorts))
      (fail ("wrong kind for '" ++ n ++ ", expected " ++ kindName want))
  pure (resolve (\env -> maybe (Left ("missing argument " ++ n)) f (M.lookup n (bindings env))))

word :: Arg -> Either String String
word (WordArg s) = Right s
word (Shadowed s) = Right s
word (PrivateLabel _) = Left "a private label can only be used as a label"
word _ = Left "expected name"

labelWord :: Arg -> Either String String
labelWord (PrivateLabel s) = Right s
labelWord (Shadowed s) = Left ("label " ++ s ++ " is ambiguous: pass ." ++ s
                               ++ " for the macro's own label, or rename that label")
labelWord x = word x

integer :: Params -> Form Integer
-- Keep the old no-space rule: `char '-'` does not skip blanks, while
-- `symbol "-"` would accept `- 1`. Numeric values stay adjacent to the sign.
integer ps = parameter ps Val get <|> fixed (option id (char '-' $> negate) <*> number)
  where get (Literal v) = Right v
        get _ = Left "expected Val"

bounded :: String -> Integer -> Integer -> Form Integer -> Form Int
bounded msg lo hi p = Compose $ do
  x <- getCompose p
  pure $ resolve $ \env -> do
    n <- run env x
    if n < lo || n > hi then Left msg else Right (fromInteger n)

identifier :: Params -> Form Name
identifier ps = identifierAs ps word

-- The function decides what a single quoted parameter may stand for.
identifierAs :: Params -> (Arg -> Either String Name) -> Form Name
identifierAs ps use = concatName <|> parameter ps Ident use <|> fixed name
  where
    concatName = Compose $ do
      a <- symbol "{{" *> getCompose (parameter ps Ident word)
      b <- symbol "}_{" *> getCompose (parameter ps Ident word) <* symbol "}}"
      pure $ resolve $ \env -> do
        x <- run env a
        y <- run env b
        -- Repeated doubling via nested arguments must stay bounded.
        when (length x + length y >= 256) (Left "generated identifier too long")
        pure (x ++ "_" ++ y)

ops :: (Enum a, Bounded a, Show a) => [(String,a)]
ops = [(mnemonic k,k) | k <- [minBound..maxBound]]

loads, stores, binaries, immediates, branches :: [String]
loads = map fst (ops :: [(String,Load)])
stores = map fst (ops :: [(String,Store)])
binaries = map fst (ops :: [(String,BinOp)])
immediates = map fst (ops :: [(String,ImmOp)])
branches = map fst (ops :: [(String,BranchOp)])

opNames :: Sort -> [String]
opNames LoadArg = loads
opNames StoreArg = stores
opNames BinaryArg = binaries
opNames ImmArg = immediates
opNames BranchArg = branches
opNames Instr = loads ++ stores ++ binaries ++ immediates ++ branches
opNames _ = []

argument :: Params -> Maybe Labels -> Sort -> Form Arg
argument ps locals k = case k of
  RegArg -> parameter ps k Right <|> fixed (WordArg <$> reg)
  -- Forward a parameter unchanged, so that nested calls keep what it stands for.
  Ident -> parameter ps Ident Right <|> (PrivateLabel <$> ownLabel) <|> (classify <$> identifier ps)
  Val -> Literal <$> integer ps
  TypeArg -> parameter ps k Right <|> fixed (TypeValue <$> shape)
  _ -> Compose $ do
    e <- getCompose (parameter ps k word <|> fixed name)
    pure $ resolve $ \env -> do
      op <- run env e
      if op `elem` opNames k then Right (WordArg op)
        else Left ("expected " ++ kindName k ++ " mnemonic, got " ++ op)
  where
    -- `char '.'` keeps `.done` strict. `symbol "."` would accept `. done`.
    ownLabel = Compose (char '.' *> maybe (fail "pass a routine's label without the dot")
                                          (getCompose . privateLabel) locals)
    classify n | maybe False (M.member ('.':n) . ownLabels) locals = Shadowed n
               | otherwise = WordArg n

-- Numeric labels are private to this expansion. The spelling is an integer,
-- as in GNU assembler, so `01` and `1` name the same label. Comparing the
-- raw digit strings would reject `1b` after `01:`. A number has one
-- definition, so direction errors stay unambiguous even in unused macros.
-- A macro that emits several entries has one table for each, as a routine does.
data Labels = Labels { ownLabels :: M.Map String Int, elsewhere :: S.Set String } deriving Eq

-- The key of a label definition: a number, or a name with its dot.
labelKey :: Parser String
labelKey = (numericLabel <|> ((:) <$> char '.' <*> name)) <* horizontal <* symbol ":"

numericLabel :: Parser String
numericLabel = show <$> (read <$> many1 digit :: Parser Integer)

-- The rest of a dotted label that this macro defines, in its own namespace.
privateLabel :: Labels -> Form Name
privateLabel table = Compose $ do
  n <- name
  when (S.member ('.':n) (elsewhere table)) (fail ("label ." ++ n ++ " belongs to another entry of this macro"))
  unless (M.member ('.':n) (ownLabels table)) (fail ("unknown macro label ." ++ n))
  pure (resolve (\env -> Right (prefix env ++ "local_" ++ n)))

instruction :: Params -> Maybe Labels -> Int -> Form Op
instruction ps locals line = choiceF
  [ Label <$> (definition <* sym ":")
  , attempt (Immediate <$> op ImmArg <*> dest <*> r <* comma <*> imm)
  , attempt (Binary <$> op BinaryArg <*> dest <*> r <* comma <*> r)
  , kw "lui" *> (Lui <$> dest <*> integer ps)
  , kw "mmio" *> access MMIO
  , attempt (access Memory)
  , kw "fence" *> kw "iorw" *> comma *> kw "iorw" $> Fence
  , Branch <$> op BranchArg <*> r <* comma <*> r <* comma <*> target
  , kw "jal" *> kw "zero" *> comma *> (Jump <$> target)
  , kw "csrr" *> (ReadCSR <$> dest <*> fixed (choice [keyword n $> n | n <- ["mcause","mepc","mtval"]]))
  , kw "csrw" *> kw "mepc" *> sym "<-" *> (WritePC <$> r)
  , kw "mret" $> Mret
  , kw "pseudo" *> choiceF
      [ kw "lla" *> (Address <$> dest <* sym "&" <*> ident)
      , kw "mmio" *> (DeviceBase <$> dest <* sym "&" <*> ident)
      , kw "irq_save" *> (Mask <$> r), kw "irq_restore" *> (Restore <$> r)
      , kw "call" *> (Call <$> ident), kw "ret" $> Ret ] ]
  where
    choiceF = Compose . choice . map getCompose
    attempt = Compose . try . getCompose
    sym = fixed . symbol
    kw = fixed . keyword
    comma = sym ","
    r = parameter ps RegArg word <|> fixed reg
    dest = r <* sym "<-"
    ident = identifier ps
    imm = bounded "expected a signed 12-bit immediate (-2048..2047)" (-2048) 2047 (integer ps)
    owner = attempt (parameter ps TypeArg layoutName) <|> ident
    layoutName (TypeValue (Record n)) = Right n
    layoutName _ = Left "expected a named layout type"
    offset = attempt (At <$> imm) <|> (Member <$> owner <* sym "." <*> ident)
    base = sym "[" *> r <* sym "]"
    access spaceKind = attempt (ReadMem spaceKind <$> op LoadArg <*> dest <*> offset <*> base)
                    <|> (WriteMem spaceKind <$> op StoreArg <*> offset <*> base <* sym "<-" <*> r)
    op :: (Enum a, Bounded a, Show a) => Sort -> Form a
    op k = parameter ps k (\arg -> do
      n <- word arg
      maybe (Left ("wrong instruction class for " ++ n)) Right (lookup n ops)) <|> fixed opcode
    private n = Compose (pure (resolve (\env -> Right (prefix env ++ n))))
    -- Dotted labels use `char '.'`, matching the collector and the old parser.
    dotted = fixed (char '.') *> (external <|> local)
    external = Compose (lookAhead (oneOf "'{") *> getCompose (identifierAs ps labelWord))
    local = maybe (fixed name) privateLabel locals
    definition = dotted <|> Compose (do
      n <- lexeme numericLabel
      when (locals == Nothing) (fail "numeric labels require a macro")
      getCompose (private ("num_" ++ n)))
    target = dotted <|> Compose (do
      n <- numericLabel
      dir <- lexeme (oneOf "fb")
      case locals >>= M.lookup n . ownLabels of
        Just i | (if dir == 'f' then i > line else i < line) -> getCompose (private ("num_" ++ n))
        _ -> fail ("unresolved numeric label " ++ n ++ [dir]))

member :: Params -> Form Field
member ps = (fixed (keyword "pad") *> (Pad <$> here <*> size 1))
        <|> (fixed (keyword "field") *> (Placed <$> here <*> identifier ps <* fixed (symbol ":")
             <*> fieldType <* fixed (symbol "@") <*> size 0))
  where
    here = Compose (pure (resolve (Right . site)))
    size lo = bounded "invalid layout size or offset" lo 2147483647 (integer ps)
    fieldType = parameter ps TypeArg get <|> fixed scalar
    get (TypeValue (Cell w)) = Right w
    get _ = Left "field needs a scalar type"

-- Commit to entry syntax only after the keyword or a complete bare label.
-- In particular, leave legacy declarations and mnemonic parameters alone.
boundary :: Params -> Parser Node
boundary ps = Boundary <$> (header <|> labelDef)
  where
    ident = getCompose (identifier ps)
    header = do
      (ctor,n) <- entryHead ps ((keyword "extern" $> External) <|> (Contract <$> definedKind))
      sig <- entrySignature
      pure (ctor <$> n <*> pure sig)
    labelDef = try $ do
      n <- ident <* symbol ":" <* lookAhead (eof <|> (() <$ oneOf "#\r"))
      pure (EntryLabel <$> n)

-- The start of an entry contract, up to its register bindings.
entryHead :: Params -> Parser a -> Parser (a,Expr Name)
entryHead ps kind = try $ (,) <$> kind
  <*> (getCompose (identifier ps) <* symbol ":" <* keyword "entry" <* lookAhead (char '('))

-- Contracts that start a body here, unlike extern.
definedKind :: Parser Kind
definedKind = choice [keyword "export" $> Export, keyword "trap" $> Trap, pure Local]

type Row = (Int,String)
data Group = Definition Int Name [Sort] [Name] [Row] | RecordBody Int Name [Row] | Single Row

parseSource :: FilePath -> String -> Either String Surface
parseSource file input = do
  groups <- split [(i,s) | (i,s) <- zip [1..] (lines input), meaningful s]
  sigs <- foldM add M.empty groups
  macros <- mapM (definition sigs) [g | g@Definition{} <- groups]
  items <- mapM (item sigs) [g | g <- groups, not (isDef g)]
  pure (Surface (M.fromList macros) items)
  where
    meaningful s = case dropWhile isSpace s of { [] -> False; '#':_ -> False; _ -> True }
    isDef Definition{} = True
    isDef _ = False
    at i msg = Left (show i ++ ": " ++ msg)
    parseRow (i,s) p = case parse (setPosition (newPos file i 1) *> horizontal *> p
                            <* optional (char '#' *> many (noneOf "\r")) <* optional (char '\r') <* eof) file s of
      Left e -> Left (show i ++ ":" ++ show (sourceColumn (errorPos e)) ++ ": " ++ unwords (drop 1 (lines (show e))))
      Right x -> Right x
    indented (_,c:_) = isSpace c
    indented _ = False
    block i rest = case span indented rest of
      ([],_) -> at i "expected indented body"
      pair -> Right pair
    kind = name >>= \k -> maybe (fail ("unknown operand kind " ++ k ++ ", expected "
                                      ++ unwords (map fst kindNames))) pure (lookup k kindNames)
    macroName = name <* symbol ":" <* keyword "macro"
    isMacro row = either (const False) (const True) (parseRow row (macroName *> many anyChar))
    split [] = Right []
    split (row@(i,s):rest)
      | isMacro row = do
          (n,ks) <- parseRow row ((,) <$> macroName <*> many kind)
          when (indented row) (at i "macro must start at left margin")
          case rest of
            [] -> at i "missing macro equation"
            eq:more -> do
              (d,ns) <- parseRow eq ((,) <$> name <*> many quoted <* symbol "=")
              when (indented eq || n /= d || length ns /= length ks) (at i "macro equation does not match signature")
              when (S.size (S.fromList ns) /= length ns) (at i "duplicate macro parameter")
              (body,after) <- block i more
              (Definition i n ks ns body :) <$> split after
      | Right n <- parseRow row (keyword "layout" *> name <* symbol "=") = do
          when (indented row) (at i "layout must start at left margin")
          (body,after) <- block i rest
          (RecordBody i n body :) <$> split after
      | otherwise = (Single (i,s) :) <$> split rest
    add m (Definition i n ks _ _) = do
      when (M.member n m) (at i ("duplicate macro " ++ n))
      when (n `elem` opNames Instr ++ words "lui mmio fence jal csrr csrw mret pseudo field pad section struct registers device layout extension trap extern export macro")
        (at i ("reserved macro name " ++ n))
      pure (M.insert n ks m)
    add m _ = Right m
    labels m row@(i,_) = case parseRow row labelKey of
      Right n | M.member n m -> at i ("duplicate macro label " ++ n)
              | otherwise -> Right (M.insert n i m)
      Left _ -> Right m
    definition sigs (Definition i n ks ns rows) = do
      let ps = M.fromList (zip ns ks)
          starts row = isRight (parseRow row (entryHead ps definedKind *> many anyChar))
          -- Rows before the first contract continue the caller's routine.
          bodies [] = []
          bodies (r:rs) = let (own,others) = break starts rs in (r:own) : bodies others
          every = S.fromList (rights [parseRow row labelKey | row <- rows])
          body rs = do
            ls <- foldM labels M.empty rs
            mapM (node sigs ps (Just (Labels ls (S.difference every (M.keysSet ls))))) rs
      nodes <- concat <$> mapM body (bodies rows)
      pure (n,Macro i ns nodes)
    definition _ _ = Left "expected macro"
    item sigs (Single row@(i,_)) = (,) i <$> parseRow row
      ((Body <$> boundary M.empty) <|> (Plain <$> statement) <|> (Body <$> nodeParser sigs M.empty Nothing i))
    item sigs (RecordBody i n rows) = (,) i . Explicit n <$> mapM (node sigs M.empty Nothing) rows
    item _ _ = Left "expected declaration"
    node sigs ps ls row@(i,_) = (,) i <$> parseRow row (nodeParser sigs ps ls i)
    nodeParser sigs ps ls i = choice
      [ boundary ps
      , MemberDef <$> getCompose (member ps)
      , do (n,ks) <- try (do n <- name; maybe parserZero (pure . (,) n) (M.lookup n sigs))
           let arg k = getCompose (argument ps ls k) <?> ("argument of " ++ n ++ " (" ++ kindName k ++ ")")
           args <- mapM arg ks
           more <- optionMaybe (lookAhead (noneOf "#\r"))
           when (more /= Nothing) (fail ("too many arguments for " ++ n))
           pure (Apply n args)
      , Code <$> getCompose (instruction ps ls i)
      , do n <- try (name >>= \x -> if x `elem` opNames Instr then parserZero else pure x)
           fail ("unknown instruction or macro " ++ n) ]
