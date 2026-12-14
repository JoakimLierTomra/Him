-- | A small backtracking regular expression engine (ADR regex-engine), enough for
-- tree-sitter query predicates (@#match?@, @#lua-match?@) and, later,
-- regex search. There is no regex library among GHC's boot libraries.
--
-- Supported: literals and escapes, @.@, classes @[a-z]@ / @[^…]@ with
-- @\\d \\w \\s@ (and their negations), anchors @^ $ \\b@, groups (capturing
-- or @(?:…)@), alternation, and @* + ? {m} {m,} {m,n}@, greedy or lazy
-- (a trailing @?@). Not supported: backreferences and lookaround.
--
-- Search ("Him.Search") compiles with case folding ('compileRegexWith'),
-- finds matches from a column ('findRegexFrom', 'regexMatches'), and skips
-- lines without the pattern's literal part ('regexLiteral') before running
-- the matcher on them.
module Him.Regex
  ( Regex
  , compileRegex
  , compileRegexWith
  , compileLua
  , matchesRegex
  , findRegex
  , findRegexFrom
  , regexMatches
  , regexLiteral
  , regexFolds
  , escapeRegex
  , hasRegexSyntax
  ) where

import Data.Char (isAlphaNum, isDigit, isSpace, isUpper, toLower)
import Data.Text (Text)
import Data.Text qualified as T

-- | A compiled pattern; with case folding, text is lower-cased (character by
-- character) before matching, and so is the pattern.
data Regex = Regex !Bool !Node
  deriving stock (Eq, Show)

data Node
  = Empty
  | Lit !Char
  | AnyChar
  | Set !Bool ![Item]
  -- ^ Negated?, items.
  | LineStart
  | LineEnd
  | WordBoundary
  | Seq ![Node]
  | Alt ![Node]
  | Repeat !Int !(Maybe Int) !Bool !Node
  -- ^ Minimum, maximum, greedy.
  deriving stock (Eq, Show)

data Item = Range !Char !Char | Predicate !Char
  -- ^ A class letter: d w s D W S (and Lua's a l u p x c).
  deriving stock (Eq, Show)

-- * Parsing

compileRegex :: Text -> Either Text Regex
compileRegex = compileRegexWith False

-- | Compile, ignoring case when asked to.
compileRegexWith :: Bool -> Text -> Either Text Regex
compileRegexWith fold src = case alternation (T.unpack src) of
  Right (node, []) -> Right (Regex fold (if fold then lowerNode node else node))
  Right (_, rest) -> Left ("regex: unexpected " <> T.pack (take 10 rest))
  Left e -> Left e

-- | The pattern for lower-cased text.
lowerNode :: Node -> Node
lowerNode = \case
  Lit c -> Lit (toLower c)
  Set neg items -> Set neg (concatMap lowerItem items)
  Seq ns -> Seq (map lowerNode ns)
  Alt ns -> Alt (map lowerNode ns)
  Repeat lo hi g n -> Repeat lo hi g (lowerNode n)
  n -> n
  where
    lowerItem = \case
      Range a b
        | isUpper a && isUpper b -> [Range a b, Range (toLower a) (toLower b)]
      item -> [item]

-- | Does the regex ignore case?
regexFolds :: Regex -> Bool
regexFolds (Regex fold _) = fold

-- | Text that matches only itself as a regex.
escapeRegex :: Text -> Text
escapeRegex = T.concatMap (\c -> if c `elem` regexSpecial then T.pack ['\\', c] else T.singleton c)

-- | Does the text use regex syntax (anything but literal characters)?
hasRegexSyntax :: Text -> Bool
hasRegexSyntax = T.any (`elem` regexSpecial)

regexSpecial :: String
regexSpecial = "\\.^$|?*+()[]{}"

-- | The longest run of literal characters every match contains (as the
-- text to match is folded), if any: lines without it cannot match.
regexLiteral :: Regex -> Maybe Text
regexLiteral (Regex _ node) = case node of
  Seq ns -> longest (runs ns)
  Lit c -> Just (T.singleton c)
  _ -> Nothing
  where
    runs ns = case span isLit ns of
      ([], []) -> []
      ([], _ : rest) -> runs rest
      (lits, rest) -> T.pack [c | Lit c <- lits] : runs rest
    isLit = \case
      Lit _ -> True
      _ -> False
    longest = \case
      [] -> Nothing
      ts -> Just (foldr1 (\a b -> if T.length a >= T.length b then a else b) ts)

type P a = String -> Either Text (a, String)

alternation :: P Node
alternation s = do
  (first, rest) <- sequence' s
  case rest of
    '|' : rest' -> do
      (other, rest'') <- alternation rest'
      let others = case other of
            Alt ns -> ns
            n -> [n]
      pure (Alt (first : others), rest'')
    _ -> pure (first, rest)

sequence' :: P Node
sequence' = go []
  where
    go acc s = case s of
      [] -> done acc s
      c : _ | c == '|' || c == ')' -> done acc s
      _ -> do
        (atom, rest) <- atomP s
        (node, rest') <- quantifier atom rest
        go (node : acc) rest'
    done acc s = Right (Seq (reverse acc), s)

quantifier :: Node -> P Node
quantifier atom s = case s of
  '*' : rest -> lazy 0 Nothing rest
  '+' : rest -> lazy 1 Nothing rest
  '?' : rest -> lazy 0 (Just 1) rest
  '{' : rest
    | (digits, rest1) <- span isDigit rest
    , not (null digits) ->
        let lo = read digits
         in case rest1 of
              '}' : rest2 -> lazy lo (Just lo) rest2
              ',' : '}' : rest2 -> lazy lo Nothing rest2
              ',' : rest2
                | (digits2, '}' : rest3) <- span isDigit rest2
                , not (null digits2) ->
                    lazy lo (Just (read digits2)) rest3
              _ -> Right (atom, s)
  _ -> Right (atom, s)
  where
    lazy lo hi rest = case rest of
      '?' : rest' -> Right (Repeat lo hi False atom, rest')
      _ -> Right (Repeat lo hi True atom, rest)

atomP :: P Node
atomP = \case
  '(' : '?' : ':' : rest -> group rest
  '(' : rest -> group rest
  '[' : rest -> setP rest
  '.' : rest -> Right (AnyChar, rest)
  '^' : rest -> Right (LineStart, rest)
  '$' : rest -> Right (LineEnd, rest)
  '\\' : 'b' : rest -> Right (WordBoundary, rest)
  '\\' : c : rest
    | c `elem` ("dwsDWS" :: String) -> Right (Set False [Predicate c], rest)
    | otherwise -> Right (Lit (escaped c), rest)
  ['\\'] -> Left "regex: trailing backslash"
  c : rest -> Right (Lit c, rest)
  [] -> Right (Empty, [])
  where
    group s = do
      (node, rest) <- alternation s
      case rest of
        ')' : rest' -> Right (node, rest')
        _ -> Left "regex: missing )"

escaped :: Char -> Char
escaped = \case
  'n' -> '\n'
  't' -> '\t'
  'r' -> '\r'
  c -> c

setP :: P Node
setP s0 =
  let (neg, s1) = case s0 of
        '^' : r -> (True, r)
        _ -> (False, s0)
   in go neg [] True s1
  where
    go neg acc first = \case
      ']' : rest | not first -> Right (Set neg (reverse acc), rest)
      '\\' : c : rest
        | c `elem` ("dwsDWS" :: String) -> go neg (Predicate c : acc) False rest
        | otherwise -> range neg acc (escaped c) rest
      c : rest -> range neg acc c rest
      [] -> Left "regex: missing ]"
    range neg acc a = \case
      '-' : b : rest | b /= ']' -> go neg (Range a b : acc) False rest
      rest -> go neg (Range a a : acc) False rest

-- | A Lua pattern (tree-sitter's @#lua-match?@), translated: @%a %d %l %s
-- %u %w %p %x %c@ classes (upper case negates), @%@ escapes, and @-@ for a
-- lazy @*@.
compileLua :: Text -> Either Text Regex
compileLua = compileRegex . T.pack . go False . T.unpack
  where
    go inSet = \case
      '%' : c : rest
        | Just (neg, cls) <- luaClass c ->
            (if inSet then cls else "[" <> (if neg then "^" else "") <> cls <> "]") <> go inSet rest
        | otherwise -> '\\' : c : go inSet rest
      '[' : rest | not inSet -> '[' : go True rest
      ']' : rest | inSet -> ']' : go False rest
      '-' : rest | not inSet -> "*?" <> go inSet rest
      c : rest
        | not inSet && c `elem` ("(){}|" :: String) -> '\\' : c : go inSet rest
        | otherwise -> c : go inSet rest
      [] -> []
    -- Lua classes as set contents (ASCII), and whether upper case negated
    -- them (only honoured outside a set).
    luaClass c =
      (\cls -> (isUpper c, cls)) <$> lookup (toLower c) classes
    classes =
      [ ('a', "a-zA-Z")
      , ('d', "0-9")
      , ('l', "a-z")
      , ('u', "A-Z")
      , ('s', " \\t\\n\\r\f\v")
      , ('w', "a-zA-Z0-9")
      , ('x', "0-9a-fA-F")
      , ('p', "!-/:-@\\[-`{-~")
      , ('c', "\0-\31")
      ]

-- * Matching

-- | Does the regex match anywhere in the text?
matchesRegex :: Regex -> Text -> Bool
matchesRegex re t = case findRegex re t of
  Just _ -> True
  Nothing -> False

-- | The first match: start and end (character offsets).
findRegex :: Regex -> Text -> Maybe (Int, Int)
findRegex (Regex fold node) t = go 0 Nothing (T.unpack (prepare fold t))
  where
    go i prev rest = case run node i prev rest (\j _ -> Just j) of
      Just j -> Just (i, j)
      Nothing -> case rest of
        c : rest' -> go (i + 1) (Just c) rest'
        [] -> Nothing

prepare :: Bool -> Text -> Text
prepare fold t = if fold then T.map toLower t else t

-- | The first non-empty match starting at a character offset or later:
-- start and end (exclusive). What comes before the offset still counts
-- for @^@ and @\\b@.
findRegexFrom :: Regex -> Int -> Text -> Maybe (Int, Int)
findRegexFrom (Regex fold node) from t
  | from > T.length t = Nothing
  | otherwise = go from prev0 (T.unpack (T.drop from t'))
  where
    t' = prepare fold t
    prev0 = if from > 0 then Just (T.index t' (from - 1)) else Nothing
    nonEmpty i j _ = if j > i then Just j else Nothing
    go i prev rest = case run node i prev rest (nonEmpty i) of
      Just j -> Just (i, j)
      Nothing -> case rest of
        c : rest' -> go (i + 1) (Just c) rest'
        [] -> Nothing

-- | Every non-empty match, left to right, none overlapping: starts and
-- ends (exclusive).
regexMatches :: Regex -> Text -> [(Int, Int)]
regexMatches re t = go 0
  where
    go i = case findRegexFrom re i t of
      Just m@(_, j) -> m : go j
      Nothing -> []

-- | Continuation-passing matcher: position, previous character, input,
-- continuation (gets the end position and the rest).
run :: Node -> Int -> Maybe Char -> String -> (Int -> String -> Maybe Int) -> Maybe Int
run node i prev input k = case node of
  Empty -> k i input
  Lit c -> one (== c)
  AnyChar -> one (/= '\n')
  Set neg items -> one (\c -> any (itemMatches c) items /= neg)
  LineStart -> if prev == Nothing || prev == Just '\n' then k i input else Nothing
  LineEnd -> case input of
    [] -> k i input
    '\n' : _ -> k i input
    _ -> Nothing
  WordBoundary ->
    let before = maybe False isWord prev
        after = case input of
          c : _ -> isWord c
          [] -> False
     in if before /= after then k i input else Nothing
  Seq ns -> seqRun ns i prev input k
  Alt ns -> firstJust [run n i prev input k | n <- ns]
  Repeat lo hi greedy n -> repeatRun lo hi greedy n i prev input k
  where
    one p = case input of
      c : rest | p c -> k (i + 1) rest
      _ -> Nothing

seqRun :: [Node] -> Int -> Maybe Char -> String -> (Int -> String -> Maybe Int) -> Maybe Int
seqRun [] i _ input k = k i input
seqRun (n : ns) i prev input k =
  run n i prev input (\j rest -> seqRun ns j (lastChar i j prev input) rest k)

-- | The character before position j, having consumed input from i.
lastChar :: Int -> Int -> Maybe Char -> String -> Maybe Char
lastChar i j prev input = if j == i then prev else Just (input !! (j - i - 1))

repeatRun :: Int -> Maybe Int -> Bool -> Node -> Int -> Maybe Char -> String -> (Int -> String -> Maybe Int) -> Maybe Int
repeatRun lo hi greedy n = go 0
  where
    go count i prev input k
      | count < lo = run n i prev input (\j rest -> if j == i then Nothing else go (count + 1) j (lastChar i j prev input) rest k)
      | Just h <- hi, count >= h = k i input
      | greedy = more `orTry` k i input
      | otherwise = k i input `orTry` more
      where
        -- Each further repetition must consume something (no empty loops).
        more = run n i prev input (\j rest -> if j == i then Nothing else go (count + 1) j (lastChar i j prev input) rest k)
    orTry (Just x) _ = Just x
    orTry Nothing y = y

firstJust :: [Maybe a] -> Maybe a
firstJust = \case
  Just x : _ -> Just x
  Nothing : rest -> firstJust rest
  [] -> Nothing

itemMatches :: Char -> Item -> Bool
itemMatches c = \case
  Range a b -> a <= c && c <= b
  Predicate p -> case p of
    'd' -> isDigit c
    'w' -> isWord c
    's' -> isSpace c
    'D' -> not (isDigit c)
    'W' -> not (isWord c)
    'S' -> not (isSpace c)
    _ -> False

isWord :: Char -> Bool
isWord c = isAlphaNum c || c == '_'
