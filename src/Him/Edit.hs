-- | Pure edits. Each takes the buffer and a range and returns the new buffer
-- and the range afterwards. Insert-mode edits treat the head as a gap
-- (insertion point) before the character it covers.
module Him.Edit
  ( Edit
  , applyEdits
  , insertAtHead
  , insertNewline
  , insertNewlineWith
  , openLineWith
  , openLineAt
  , deleteBackward
  , deleteForward
  , deleteSelection
  , openLine
  , LineDirection (..)
  , selectionText
  , pasteAfter
  , pasteBefore
  , replaceWith
  , replaceChars
  , mapChars
  , LineEdit (..)
  , editLines
  , selectedLines
  , joinLines
  , autoPairs
  , insertPaired
  , deletePairBackward
  , deleteWordBackward
  , deleteToLineStart
  , incrementNumber
  , reflowLines
  , reflowParagraph
  , alignSelections
  ) where

import Data.Char (isAlphaNum, isDigit, isSpace)
import Data.IntMap.Strict qualified as IntMap
import Data.IntSet qualified as IntSet
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Him.Buffer
import Him.Position (Pos (..))
import Him.Selection
import Him.TextWidth (displayCol)

type Edit = Buffer -> Range -> (Buffer, Range)

-- | Which side of the range's lines 'openLine' opens a line on.
data LineDirection = Above | Below
  deriving stock (Eq, Show)

-- | Apply an edit to every range of a selection; the edit is told the
-- range's index (e.g. to paste the matching register value).
--
-- The ranges are applied from the last to the first. An edit only changes
-- text around its own range, which lies before every range already
-- edited, so the results so far are kept as distances from the end of the
-- buffer (lines from the last line, characters from the end of their line),
-- which an edit further up does not change. That avoids mapping positions
-- through each change. Overlapping ranges are merged first.
applyEdits :: (Int -> Edit) -> Buffer -> Selection -> (Buffer, Selection)
applyEdits f b0 sel0 = case ranges sel of
  [r] -> let (b, r') = f 0 b0 r in (b, modifyPrimary (const r') sel)
  rs ->
    let step (b, done) (i, r) = let (b', r') = f i b r in (b', fromEnd b' r' : done)
        (b1, results) = foldl step (b0, []) (reverse (zip [0 ..] rs))
        rs' = map (toEnd b1) results
     in (b1, fromMaybe sel (fromRanges rs' (primaryIndex sel)))
  where
    sel = normalize sel0
    fromEnd b (Range a h w) = (distance b a, distance b h, w)
    toEnd b (a, h, w) = Range (position b a) (position b h) w
    distance b (Pos l c) = (lineCount b - 1 - l, lineLength l b - c)
    position b (dl, dc) =
      let l = max 0 (lineCount b - 1 - dl)
       in Pos l (max 0 (lineLength l b - dc))

insertAtHead :: Text -> Edit
insertAtHead t b r = let (b', p) = insertText (rangeHead r) t b in (b', point p)

-- | Split the line at the head, keeping the current line's indentation.
insertNewline :: Edit
insertNewline b r = insertAtHead ("\n" <> indentOf (posLine (rangeHead r)) b) b r

-- | Split the line at the head; the new line gets the indentation given
-- (else the current line's). With a level of indentation to add, between
-- an opening bracket and its closer the closer goes onto a line of its
-- own below, and the cursor onto a line between them, a level further in
-- (as Helix does).
insertNewlineWith :: Maybe Text -> Maybe Text -> Edit
insertNewlineWith pairLevel given b r = case pairLevel of
  Just unit | between ->
    let (b1, p) = insertText h ("\n" <> indent <> unit) b
        (b2, _) = insertText p ("\n" <> indent) b1
     in (b2, point p)
  _ -> insertAtHead ("\n" <> indent) b r
  where
    h = rangeHead r
    indent = fromMaybe (indentOf (posLine h) b) given
    between = case (if posCol h > 0 then charAt (Pos (posLine h) (posCol h - 1)) b else Nothing, charAt h b) of
      (Just o, Just c) -> (o, c) `elem` [('(', ')'), ('[', ']'), ('{', '}')]
      _ -> False

-- | Where a new line for 'openLine' starts, as a line break typed there:
-- the end of the range's last line (below), or of the line before its
-- first (above; 'Nothing' on the first line).
openLineAt :: LineDirection -> Buffer -> Range -> Maybe Pos
openLineAt Below b r = let l = posLine (rangeEnd r) in Just (Pos l (lineLength l b))
openLineAt Above b r = let l = posLine (rangeStart r) in if l > 0 then Just (Pos (l - 1) (lineLength (l - 1) b)) else Nothing

-- | 'openLine' with the new line's indentation given (else its
-- neighbour's).
openLineWith :: LineDirection -> Maybe Text -> Edit
openLineWith Above given b r =
  let l = posLine (rangeStart r)
      indent = fromMaybe (indentOf l b) given
      (b', _) = insertText (Pos l 0) (indent <> "\n") b
   in (b', point (Pos l (T.length indent)))
openLineWith Below given b r =
  let l = posLine (rangeEnd r)
   in insertNewlineWith Nothing given b (point (Pos l (lineLength l b)))

indentOf :: Int -> Buffer -> Text
indentOf l b = T.takeWhile (\c -> isSpace c && c /= '\n') (lineAt l b)

deleteBackward :: Edit
deleteBackward b r
  | p == h = (b, r)
  | otherwise = (deleteRange p h b, point p)
  where
    h = rangeHead r
    p = prevPos b h

deleteForward :: Edit
deleteForward b r = (deleteRange h (nextPos b h) b, point h)
  where
    h = rangeHead r

-- | Delete everything the range covers. When the range reaches the end of the
-- file and starts at a line start, the newline before it goes too, so that
-- deleting the last line(s) with @x d@ removes them completely.
deleteSelection :: Edit
deleteSelection b r
  | removesTrailingLines = (deleteRange (prevPos b s) to b, point (Pos (posLine s - 1) 0))
  | otherwise = let b' = deleteRange s to b in (b', point (clampPos b' s))
  where
    s = rangeStart r
    e = rangeEnd r
    to = nextPos b e
    removesTrailingLines = e == endPos b && posCol s == 0 && posLine s > 0

-- | @O@ / @o@: start a new line above the range's first line or below its
-- last line, as in Helix, with that line's indentation; the head goes
-- after that indentation.
openLine :: LineDirection -> Edit
openLine Above b r =
  let (b', _) = insertText (Pos l 0) (indent <> "\n") b
   in (b', point (Pos l (T.length indent)))
  where
    l = posLine (rangeStart r)
    indent = indentOf l b
openLine Below b r = insertNewline b (point (Pos l (lineLength l b)))
  where
    l = posLine (rangeEnd r)

-- | The text a range covers (inclusive of the character at its end). Whole
-- lines at the end of the file get the newline they implicitly end with, so
-- yanking the last line with @x@ is linewise like any other line.
selectionText :: Buffer -> Range -> Text
selectionText b r
  | e == endPos b && posCol s == 0 = t <> "\n"
  | otherwise = t
  where
    s = rangeStart r
    e = rangeEnd r
    t = textRange s (nextPos b e) b

-- | Text ending in a newline (e.g. yanked with @x@) is pasted as whole lines.
isLinewise :: Text -> Bool
isLinewise = T.isSuffixOf "\n"

-- | @p@: paste after the selection (linewise text: below its last line).
-- The pasted text becomes the selection.
pasteAfter :: Text -> Edit
pasteAfter t b r
  | T.null t = (b, r)
  | isLinewise t && endLine + 1 < lineCount b = pasteAt (Pos (endLine + 1) 0) t b
  | isLinewise t = selectFrom (Pos (endLine + 1) 0) (insertText (endPos b) ("\n" <> T.dropEnd 1 t) b)
  | otherwise = pasteAt (nextPos b (rangeEnd r)) t b
  where
    endLine = posLine (rangeEnd r)

-- | @P@: paste before the selection (linewise text: above its first line).
pasteBefore :: Text -> Edit
pasteBefore t b r
  | T.null t = (b, r)
  | isLinewise t = pasteAt (Pos (posLine (rangeStart r)) 0) t b
  | otherwise = pasteAt (rangeStart r) t b

-- | @R@: replace what the range covers; the new text becomes the selection.
replaceWith :: Text -> Edit
replaceWith t b r
  | T.null t = (b', point (clampPos b' s))
  | otherwise = pasteAt s t b'
  where
    s = rangeStart r
    b' = deleteRange s (nextPos b (rangeEnd r)) b

-- | @r@: replace every character the range covers with one character, as in
-- Helix; line breaks stay. The range stays too, unless the character is
-- itself a line break (@r ret@), which moves what follows.
replaceChars :: Char -> Edit
replaceChars ch b r
  | ch == '\n' = pasteAt s new b'
  | otherwise = (fst (insertText s new b'), r)
  where
    s = rangeStart r
    to = nextPos b (rangeEnd r)
    new = T.map (\c -> if c == '\n' then c else ch) (textRange s to b)
    b' = deleteRange s to b

-- | Change every character the range covers, one character for one (a
-- case change), so the range stays.
mapChars :: (Char -> Char) -> Edit
mapChars f b r = (fst (insertText s (T.map f (textRange s to b)) (deleteRange s to b)), r)
  where
    s = rangeStart r
    to = nextPos b (rangeEnd r)

pasteAt :: Pos -> Text -> Buffer -> (Buffer, Range)
pasteAt p t b = selectFrom p (insertText p t b)

-- | Select from a start position up to the last inserted character.
selectFrom :: Pos -> (Buffer, Pos) -> (Buffer, Range)
selectFrom start (b', end) = (b', Range start (max start (prevPos b' end)) Nothing)

-- | A change inside one line: at a column, remove some characters and
-- insert a text without line breaks.
data LineEdit = LineEdit
  { leColumn :: !Int
  , leRemove :: !Int
  , leInsert :: !Text
  }
  deriving stock (Eq, Show)

-- | Make changes on several lines (at most one per line) and move the
-- selection with the text: a position after a change shifts by what it
-- added or removed, one inside removed text goes to where it was.
editLines :: [(Int, LineEdit)] -> Buffer -> Selection -> (Buffer, Selection)
editLines changes b sel = (foldl change b changes, mapRanges move sel)
  where
    byLine = IntMap.fromList changes
    change buf (l, LineEdit c n t) = fst (insertText (Pos l c) t (deleteRange (Pos l c) (Pos l (c + n)) buf))
    move (Range a h _) = Range (shift a) (shift h) Nothing
    shift p@(Pos l c) = case IntMap.lookup l byLine of
      Just (LineEdit at n t)
        | c >= at + n -> Pos l (c - n + T.length t)
        | c > at -> Pos l at
      _ -> p

-- | The lines a selection touches, each once, in order.
selectedLines :: Buffer -> Selection -> [Int]
selectedLines b sel =
  [ l
  | l <- IntSet.toAscList (IntSet.fromList (concat [[posLine (rangeStart r) .. posLine (rangeEnd r)] | r <- ranges sel]))
  , l < lineCount b
  ]

-- | @J@: join each selection's lines (a selection on one line joins the next
-- line to it), as in Helix. A line break and the whitespace around it become
-- one space, or nothing when the joined line is blank. With @selectSpaces@
-- (@A-J@) the inserted spaces become the selection.
joinLines :: Bool -> Buffer -> Selection -> (Buffer, Selection)
joinLines selectSpaces b0 sel0
  | null joins = (b0, sel0)
  | selectSpaces, not (null spaces) = (b1, fromMaybe sel1 (fromRanges [point p | p <- spaces] 0))
  | otherwise = (b1, sel1)
  where
    joins =
      IntSet.toDescList . IntSet.fromList $
        [ l
        | r <- ranges sel0
        , let s = posLine (rangeStart r)
              e = posLine (rangeEnd r)
        , l <- if s == e then [s] else [s .. e - 1]
        , l + 1 < lineCount b0
        ]
    -- Bottom up, so the lines still to join keep their numbers; positions
    -- already moved (the selection, earlier spaces) follow each join.
    (b1, sel1, spaces) = foldl step (b0, sel0, []) joins
    step (b, sel, sps) l =
      let cur = lineAt l b
          next = lineAt (l + 1) b
          keep = T.dropWhileEnd blank cur
          lead = T.length (T.takeWhile blank next)
          rest = T.drop lead next
          sep = if T.null rest then "" else " "
          k = T.length keep
          at = k + T.length sep
          move p@(Pos pl c)
            | pl == l && c > k = Pos l k
            | pl == l + 1 = Pos l (at + max 0 (c - lead))
            | pl > l + 1 = Pos (pl - 1) c
            | otherwise = p
          moveRange (Range a h _) = Range (move a) (move h) Nothing
       in ( replaceLines l (l + 2) [keep <> sep <> rest] b
          , mapRanges moveRange sel
          , [Pos l k | not (T.null sep)] <> map move sps
          )
    blank c = c == ' ' || c == '\t'

-- | The pairs typed together in insert mode (the @auto-pairs@ setting).
autoPairs :: [(Char, Char)]
autoPairs = [('(', ')'), ('[', ']'), ('{', '}'), ('"', '"'), ('\'', '\''), ('`', '`')]

-- | Type a character with auto-pairs, as in Helix: an opening character
-- also inserts its closing one (with the cursor between them) when no word
-- follows; a quote only when no word comes before it either; a closing
-- character the cursor is on is stepped over instead of typed.
insertPaired :: Char -> Edit
insertPaired ch b r
  | ch `elem` map snd autoPairs && next == Just ch = (b, point (nextPos b h))
  | Just close <- lookup ch autoPairs
  , nextFree
  , close /= ch || not (maybe False wordy prev) =
      let (b', p) = insertText h (T.pack [ch, close]) b in (b', point (prevPos b' p))
  | otherwise = insertAtHead (T.singleton ch) b r
  where
    h = rangeHead r
    next = charAt h b
    prev = if posCol h == 0 then Nothing else charAt (Pos (posLine h) (posCol h - 1)) b
    nextFree = maybe True (\c -> isSpace c || c `elem` (")]}" :: String)) next
    wordy c = isAlphaNum c || c == '_'

-- | Backspace with auto-pairs: between an empty pair, both go.
deletePairBackward :: Edit
deletePairBackward b r
  | posCol h > 0
  , Just open <- charAt (Pos (posLine h) (posCol h - 1)) b
  , Just close <- lookup open autoPairs
  , charAt h b == Just close =
      (deleteRange (Pos (posLine h) (posCol h - 1)) (Pos (posLine h) (posCol h + 1)) b, point (Pos (posLine h) (posCol h - 1)))
  | otherwise = deleteBackward b r
  where
    h = rangeHead r

-- | @C-w@ in insert mode: delete the word before the cursor (and the blanks
-- after it); at a line's start, the line break.
deleteWordBackward :: Edit
deleteWordBackward b r
  | c == 0 = deleteBackward b r
  | otherwise = (deleteRange (Pos l start) h b, point (Pos l start))
  where
    h@(Pos l c) = rangeHead r
    before = T.take c (lineAt l b)
    trimmed = T.dropWhileEnd isSpace before
    kind x = if isAlphaNum x || x == '_' then 0 else if isSpace x then 1 else 2 :: Int
    word = case T.unsnoc trimmed of
      Just (_, x) -> T.takeWhileEnd (\y -> kind y == kind x) trimmed
      Nothing -> ""
    start = T.length trimmed - T.length word

-- | @C-u@ in insert mode: delete back to the line's indentation (from
-- within it, to the line's start); at a line's start, the line break.
deleteToLineStart :: Edit
deleteToLineStart b r
  | c == 0 = deleteBackward b r
  | otherwise = (deleteRange (Pos l start) h b, point (Pos l start))
  where
    h@(Pos l c) = rangeHead r
    indent = T.length (indentOf l b)
    start = if c > indent then indent else 0

-- | @C-a@ / @C-x@: add to the number under the cursor, or the next one on
-- its line, and select the result. Leading zeros keep the width.
incrementNumber :: Integer -> Edit
incrementNumber delta b r = case [n | n@(s, e, _) <- numbers, e > c || (s <= c && c < e)] of
  (s, e, t) : _ ->
    let value = read (T.unpack (T.dropWhile (== '-') t)) * (if "-" `T.isPrefixOf` t then -1 else 1) + delta
        digits = T.length (T.dropWhile (== '-') t)
        padded = if digits > 1 && T.isPrefixOf "0" (T.dropWhile (== '-') t) then T.justifyRight digits '0' (T.pack (show (abs value))) else T.pack (show (abs value))
        new = (if value < 0 then "-" else "") <> padded
        b' = fst (insertText (Pos l s) new (deleteRange (Pos l s) (Pos l e) b))
     in (b', Range (Pos l s) (Pos l (s + T.length new - 1)) Nothing)
  [] -> (b, r)
  where
    Pos l c = rangeHead r
    line = lineAt l b
    -- Every number on the line: start, end (exclusive), text. A minus
    -- belongs to it unless a word comes right before.
    numbers = go 0 (T.unpack line)
    go _ [] = []
    go i s@(x : rest)
      | isDigit x =
          let (ds, rest') = span isDigit s
              negative = i > 0 && T.index line (i - 1) == '-' && (i < 2 || not (isAlphaNum (T.index line (i - 2))))
              start = if negative then i - 1 else i
           in (start, i + length ds, T.pack (['-' | negative] <> ds)) : go (i + length ds) rest'
      | otherwise = go (i + 1) rest

-- | @:reflow@: rewrap the lines the selection touches so none is wider
-- than a width (where words allow). Paragraphs end at blank lines and where
-- the prefix changes; a prefix is the indentation and, if given, the line
-- comment token and the spaces after it, and every wrapped line keeps it.
-- Each run of touched lines is selected afterwards.
reflowLines :: Maybe Text -> Int -> Buffer -> Selection -> (Buffer, Selection)
reflowLines comment width b sel = (b', fromMaybe sel (fromRanges newRanges prim))
  where
    blocks = runs (IntSet.toAscList (IntSet.fromList (selectedLines b sel)))
    runs = \case
      [] -> []
      l : ls -> let (more, rest) = span' l ls in (l, last (l : more)) : runs rest
    span' prev = \case
      x : xs | x == prev + 1 -> let (m, r) = span' x xs in (x : m, r)
      xs -> ([], xs)
    -- Top down, with how many lines the blocks above added.
    (b', newRanges) = go 0 b blocks
    go _ buf [] = (buf, [])
    go shift buf ((s, e) : rest) =
      let s' = s + shift
          new = concatMap (reflowParagraph comment width) (paragraphs comment [lineAt l buf | l <- [s' .. e + shift]])
          buf1 = replaceLines s' (e + shift + 1) new buf
          lastLine = s' + length new - 1
          (buf2, rs) = go (shift + length new - (e - s + 1)) buf1 rest
       in (buf2, Range (Pos s' 0) (Pos lastLine (max 0 (T.length (lineAt lastLine buf1) - 1))) Nothing : rs)
    primLine = posLine (rangeHead (primary sel))
    prim = length (takeWhile (\(_, e) -> e < primLine) blocks)

-- | Group lines into paragraphs: runs with one prefix; a line with nothing
-- after its prefix is a paragraph of its own (kept as it is).
paragraphs :: Maybe Text -> [Text] -> [[Text]]
paragraphs comment = \case
  [] -> []
  l : ls
    | blankAfterPrefix l -> [l] : paragraphs comment ls
    | otherwise ->
        let (same, rest) = break (\x -> blankAfterPrefix x || linePrefix comment x /= linePrefix comment l) ls
         in (l : same) : paragraphs comment rest
  where
    blankAfterPrefix x = T.all isSpace (T.drop (T.length (linePrefix comment x)) x)

linePrefix :: Maybe Text -> Text -> Text
linePrefix comment line = indent <> marker
  where
    indent = T.takeWhile (\c -> c == ' ' || c == '\t') line
    rest = T.drop (T.length indent) line
    marker = case comment of
      Just tok | not (T.null tok), tok `T.isPrefixOf` rest -> tok <> T.takeWhile (== ' ') (T.drop (T.length tok) rest)
      _ -> ""

-- | Rewrap one paragraph's words to a width, each line with the first
-- line's prefix. A word wider than the width stays whole on its own line.
reflowParagraph :: Maybe Text -> Int -> [Text] -> [Text]
reflowParagraph comment width = \case
  [] -> []
  ls@(first : _)
    | null ws -> ls
    | otherwise -> map (prefix <>) (fill ws)
    where
      prefix = linePrefix comment first
      ws = concatMap (T.words . T.drop (T.length prefix)) ls
      room = width - T.length prefix
      fill = \case
        [] -> []
        w : rest -> line w rest
      line acc = \case
        w : rest | T.length acc + 1 + T.length w <= room -> line (acc <> " " <> w) rest
        rest -> acc : fill rest

-- | @&@: line the selections up in columns, as Helix does. The first
-- selection of each line forms the first column, the second the second,
-- and so on; spaces go in before each selection until every head in a
-- column is at the same display column (with tabs this wide). Every
-- selection must be on one line.
alignSelections :: Int -> Buffer -> Selection -> Either Text (Buffer, Selection)
alignSelections tabWidth b sel0
  | any (\r -> posLine (rangeAnchor r) /= posLine (rangeHead r)) rs = Left "align needs every selection on one line"
  | otherwise = Right (applyEdits pad b sel)
  where
    sel = normalize sel0
    rs = ranges sel
    -- (index, line, column within the line's selections, head's display column)
    entries =
      [ (i, l, k, displayCol tabWidth (lineAt l b) (posCol h))
      | (i, r, k) <- zip3 [0 :: Int ..] rs (nth (map (posLine . rangeHead) rs))
      , let h = rangeHead r
            l = posLine h
      ]
    nth ls = zipWith (\l prev -> length (filter (== l) prev)) ls (scanl (flip (:)) [] ls)
    columns = [[(i, l, c) | (i, l, k', c) <- entries, k' == k] | k <- [0 .. maximum (0 : [k | (_, _, k, _) <- entries])]]
    -- Each column is padded given what the columns before it added to
    -- each line.
    pads = snd (foldl column (IntMap.empty, IntMap.empty) columns)
    column (offsets, acc) col =
      let at l = IntMap.findWithDefault 0 l offsets
          target = maximum (0 : [c + at l | (_, l, c) <- col])
          step (offs, a) (i, l, c) =
            let n = target - (c + IntMap.findWithDefault 0 l offs)
             in (IntMap.insertWith (+) l n offs, IntMap.insert i n a)
       in foldl step (offsets, acc) col
    pad i buf r = case IntMap.findWithDefault 0 i pads of
      0 -> (buf, r)
      n ->
        let s = rangeStart r
            (buf', _) = insertText s (T.replicate n " ") buf
            shift (Pos l c) = Pos l (c + n)
         in (buf', r {rangeAnchor = shift (rangeAnchor r), rangeHead = shift (rangeHead r)})
