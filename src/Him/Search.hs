-- | Text search over a buffer.
--
-- A pattern is a regular expression ("Him.Regex") when it uses regex
-- syntax, else literal text ('compilePattern'). Like Helix's default "smart
-- case", a pattern without upper-case letters matches case-insensitively.
-- A literal scan runs in C over whole blocks of lines at a time
-- ("Him.Buffer.findForwardFrom", "Him.Native"); a regex runs line by line,
-- skipping lines without its literal part. Matches never cross lines.
module Him.Search
  ( Direction (..)
  , Needle
  , needleText
  , needleFold
  , compileNeedle
  , compilePattern
  , Match (..)
  , findMatch
  , selectMatches
  , splitMatches
  , keepMatching
  , lineMatches
  ) where

import Data.Char (isAlpha, isAscii, isUpper, toLower)
import Data.Maybe (listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Unsafe (lengthWord8)
import Him.Buffer
import Him.Native qualified as Native
import Him.Position (Pos (..))
import Him.Regex (Regex, compileRegexWith, findRegexFrom, hasRegexSyntax, matchesRegex, regexFolds, regexLiteral, regexMatches)
import Him.Selection

data Direction = Forward | Backward
  deriving stock (Eq, Show)

data Needle = Needle
  { needleText :: !Text
  , needleFold :: !Bool
  , needleChars :: !Int
  , needleRegex :: !(Maybe (Regex, Maybe Text))
  -- ^ A regex, and the literal text every match contains (folded like the
  -- text it is looked for in).
  }
  deriving stock (Eq, Show)

-- | 'Nothing' for an empty pattern or one spanning lines (matches never
-- cross lines). With smart case, case folding is switched on when it can
-- matter (the pattern has ASCII letters, none upper-case); otherwise the
-- exact search, glibc's memmem, is used.
compileNeedle :: Bool -> Text -> Maybe Needle
compileNeedle smartCase t
  | T.null t || T.any (\c -> c == '\n' || c == '\r') t = Nothing
  | otherwise = Just (Needle t (foldsFor smartCase t) (T.length t) Nothing)

foldsFor :: Bool -> Text -> Bool
foldsFor smartCase t = smartCase && not (T.any isUpper t) && T.any (\c -> isAscii c && isAlpha c) t

-- | A search pattern: a regex when it uses regex syntax, else literal text
-- (the faster scan). An error says what is wrong with it.
compilePattern :: Bool -> Text -> Either Text Needle
compilePattern smartCase t
  | T.null t = Left "no pattern"
  | not (hasRegexSyntax t) = maybe (Left "a pattern cannot span lines") Right (compileNeedle smartCase t)
  | otherwise = do
      -- Upper-case escapes (\\D \\W \\S) are classes, not letters.
      let fold = smartCase && not (T.any isUpper (T.replace "\\D" "" (T.replace "\\W" "" (T.replace "\\S" "" t))))
      re <- compileRegexWith fold t
      Right (Needle t fold (T.length t) (Just (re, regexLiteral re)))

data Match = Match
  { matchStart :: !Pos
  , matchEnd :: !Pos
  -- ^ Inclusive, like a selection.
  , matchWrapped :: !Bool
  -- ^ The search passed the end (or start) of the buffer.
  }
  deriving stock (Eq, Show)

-- | The next match after a position ('Forward'), or the previous one before
-- it ('Backward'), wrapping around the buffer when @wrap@ is set.
findMatch :: Bool -> Direction -> Needle -> Buffer -> Pos -> Maybe Match
findMatch wrap dir Needle {needleRegex = Just rx} buf pos = case dir of
  Forward -> case regexForward rx buf (nextPos' pos) of
    Just m -> Just (m False)
    Nothing | wrap -> ($ True) <$> regexForward rx buf (Pos 0 0)
    Nothing -> Nothing
  Backward -> case regexBackward rx buf pos of
    Just m -> Just (m False)
    Nothing | wrap -> ($ True) <$> regexBackward rx buf (Pos (lineCount buf - 1) maxBound)
    Nothing -> Nothing
  where
    nextPos' (Pos l c) = Pos l (c + 1)
findMatch wrap dir n buf (Pos l c) = case dir of
  Forward -> case findForwardFrom fwd (Pos l (c + 1)) buf of
    Just p -> Just (match False p)
    Nothing | wrap -> match True <$> findForwardFrom fwd (Pos 0 0) buf
    Nothing -> Nothing
  Backward -> case findBackwardBefore bwd bytes (Pos l c) buf of
    Just p -> Just (match False p)
    Nothing | wrap -> match True <$> findBackwardBefore bwd bytes (endPos buf) buf
    Nothing -> Nothing
  where
    fwd = Native.findForward (needleFold n) (needleText n)
    bwd = Native.findBackward (needleFold n) (needleText n)
    bytes = lengthWord8 (needleText n)
    match wrapped p@(Pos ml mc) = Match p (Pos ml (mc + needleChars n - 1)) wrapped

-- | The first regex match starting at a position or after it.
regexForward :: (Regex, Maybe Text) -> Buffer -> Pos -> Maybe (Bool -> Match)
regexForward (re, lit) buf (Pos l c) = listToMaybe
  [ \w -> Match (Pos i s) (Pos i (e - 1)) w
  | (i, t) <- zip [l ..] (linesFrom l buf)
  , mayMatch re lit t
  , Just (s, e) <- [findRegexFrom re (if i == l then c else 0) t]
  ]

-- | The last regex match starting before a position.
regexBackward :: (Regex, Maybe Text) -> Buffer -> Pos -> Maybe (Bool -> Match)
regexBackward (re, lit) buf (Pos l c) = listToMaybe
  [ \w -> Match (Pos i s) (Pos i (e - 1)) w
  | (i, t) <- zip [l, l - 1 .. 0] (linesDownFrom l buf)
  , mayMatch re lit t
  , (s, e) <- take 1 (reverse [m | m@(s', _) <- regexMatches re t, i /= l || s' < c])
  ]

-- | Could the line match? (It has the regex's literal part.)
mayMatch :: Regex -> Maybe Text -> Text -> Bool
mayMatch re lit t = maybe True (`T.isInfixOf` (if regexFolds re then T.map toLower t else t)) lit

-- | Every match on a line: start and end columns (exclusive), for
-- highlighting.
lineMatches :: Needle -> Text -> [(Int, Int)]
lineMatches n t = case needleRegex n of
  Just (re, lit)
    | mayMatch re lit t -> regexMatches re t
    | otherwise -> []
  Nothing -> go 0 (fold t)
  where
    needle = fold (needleText n)
    len = needleChars n
    fold x = if needleFold n then T.map asciiLower x else x
    asciiLower ch = if isAscii ch then toLower ch else ch
    go off rest = case T.breakOn needle rest of
      (before, found)
        | T.null found -> []
        | otherwise ->
            let s = off + T.length before
             in (s, s + len) : go (s + len) (T.drop len found)

-- | Helix @S@: split every range on the matches inside it; the parts
-- between them (not empty) become the selection. 'Nothing' when nothing is
-- left.
splitMatches :: Needle -> Buffer -> Selection -> Maybe Selection
splitMatches n buf sel = fromRanges (concat parts) prim
  where
    parts = map split (ranges sel)
    prim = sum (map length (take (primaryIndex sel) parts))
    split r = pieces (rangeStart r) (matchesIn n buf r)
      where
        end = rangeEnd r
        pieces from = \case
          [] -> [Range from end Nothing | from <= end]
          m : ms ->
            [Range from (prevPos buf (rangeStart m)) Nothing | from < rangeStart m]
              <> pieces (nextPos buf (rangeEnd m)) ms

-- | @K@ (keep) and @D@ (remove; Helix's @A-K@): the ranges whose text has a match,
-- or those without one. 'Nothing' when none are left.
keepMatching :: Bool -> Needle -> Buffer -> Selection -> Maybe Selection
keepMatching keep n buf sel = fromRanges kept prim
  where
    tagged = [(i, r) | (i, r) <- zip [0 :: Int ..] (ranges sel), has r == keep]
    kept = map snd tagged
    prim = length (takeWhile ((< primaryIndex sel) . fst) tagged)
    has r =
      let t = textRange (rangeStart r) (nextPos buf (rangeEnd r)) buf
       in case needleRegex n of
            Just (re, _) -> matchesRegex re t
            Nothing -> not (null (lineMatches n t))

-- | Helix @s@: replace every range by the matches inside it (each match
-- wholly inside). 'Nothing' when no range contains a match. The first
-- match in the old primary range becomes primary.
selectMatches :: Needle -> Buffer -> Selection -> Maybe Selection
selectMatches n buf sel = fromRanges (concat found) prim
  where
    found = map (matchesIn n buf) (ranges sel)
    prim = sum (map length (take (primaryIndex sel) found))

matchesIn :: Needle -> Buffer -> Range -> [Range]
matchesIn n buf r = go (before (rangeStart r))
  where
    end = rangeEnd r
    -- findMatch searches after a position, so start one column earlier.
    before (Pos l c) = Pos l (c - 1)
    go p = case findMatch False Forward n buf p of
      Just m
        | not (matchWrapped m)
        , matchEnd m <= end ->
            Range (matchStart m) (matchEnd m) Nothing : go (matchEnd m)
      _ -> []
