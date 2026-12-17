-- | A pure VT / xterm terminal emulator for the on-board terminal (ADR
-- terminal): it takes a program's output and keeps the screen it would
-- show, the lines that scrolled off the top, and the modes the program
-- set. Answers the program asks for (the cursor position) are collected
-- to be sent back.
module Him.Vt
  ( Vt
  , Cell (..)
  , Line (..)
  , newVt
  , feed
  , resize
  , takeReplies
  , vtSize
  , vtCursor
  , vtCursorVisible
  , vtAppCursor
  , vtBracketedPaste
  , vtAltScreen
  , vtTitle
  , vtScrollback
  , vtDropped
  , vtPushed
  , screenRows
  , rowLine
  , scrollbackLimit
  ) where

import Data.Bits ((.&.))
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as BC
import Data.Char (GeneralCategory (..), generalCategory, isDigit, ord)
import Data.Foldable (toList)
import Data.Maybe (fromMaybe)
import Data.Sequence (Seq)
import Data.Sequence qualified as Seq
import Data.Text (Text)
import Data.Text qualified as T
import Him.Terminal.Ansi (Color (..), PackedStyle, Style (..), Underline (..), defaultStyle, packStyle, packedDefault)
import Him.TextWidth (isWide)
import Text.Read (readMaybe)

-- | A character and its style. A wide character's second column holds
-- @'\\0'@.
data Cell = Cell !Char !PackedStyle
  deriving stock (Eq, Show)

-- | A line of text with its styled runs: (from, to, style) in characters,
-- the default style left out.
data Line = Line
  { lineText :: !Text
  , lineStyles :: ![(Int, Int, PackedStyle)]
  }
  deriving stock (Eq, Show)

type Row = Seq Cell

data Cursor = Cursor
  { curRow :: !Int
  , curCol :: !Int
  , curStyle :: !Style
  , curGraphics :: !Bool
  }
  deriving stock (Eq, Show)

data Vt = Vt
  { vtRows :: !Int
  , vtCols :: !Int
  , vtScreen :: !(Seq Row)
  , -- | The main screen while the alternate one is shown.
    vtMain :: !(Maybe (Seq Row))
  , vtScrollback :: !(Seq Line)
  , -- | How many lines have left the scrollback (beyond the limit): the
    -- scrollback's first line is line 'vtDropped' of all that scrolled.
    vtDropped :: !Int
  , vtRow :: !Int
  , vtCol :: !Int
  , vtWrapNext :: !Bool
  , vtStyle :: !Style
  , vtSaved :: !(Maybe Cursor)
  , vtTop :: !Int
  , vtBottom :: !Int
  , vtAppCursor :: !Bool
  , vtBracketedPaste :: !Bool
  , vtAutowrap :: !Bool
  , vtInsert :: !Bool
  , vtOrigin :: !Bool
  , vtCursorVisible :: !Bool
  , -- | G0 and G1 are DEC special graphics (line drawing); which is shifted in.
    vtG0 :: !Bool
  , vtG1 :: !Bool
  , vtShifted :: !Bool
  , vtLastChar :: !Char
  , vtTitle :: !Text
  , -- | An escape sequence that has not been completed yet.
    vtPending :: !Text
  , vtReplies :: ![ByteString]
  }
  deriving stock (Eq, Show)

scrollbackLimit :: Int
scrollbackLimit = 10000

newVt :: (Int, Int) -> Vt
newVt (rows0, cols0) =
  Vt
    { vtRows = rows
    , vtCols = cols
    , vtScreen = Seq.replicate rows (blankRow cols packedDefault)
    , vtMain = Nothing
    , vtScrollback = Seq.empty
    , vtDropped = 0
    , vtRow = 0
    , vtCol = 0
    , vtWrapNext = False
    , vtStyle = defaultStyle
    , vtSaved = Nothing
    , vtTop = 0
    , vtBottom = rows - 1
    , vtAppCursor = False
    , vtBracketedPaste = False
    , vtAutowrap = True
    , vtInsert = False
    , vtOrigin = False
    , vtCursorVisible = True
    , vtG0 = False
    , vtG1 = False
    , vtShifted = False
    , vtLastChar = ' '
    , vtTitle = ""
    , vtPending = ""
    , vtReplies = []
    }
  where
    rows = max 1 rows0
    cols = max 1 cols0

-- | (rows, columns).
vtSize :: Vt -> (Int, Int)
vtSize vt = (vtRows vt, vtCols vt)

-- | The cursor's (row, column) on the screen.
vtCursor :: Vt -> (Int, Int)
vtCursor vt = (vtRow vt, vtCol vt)

vtAltScreen :: Vt -> Bool
vtAltScreen = maybe False (const True) . vtMain

-- | How many lines have scrolled off the top in all (including those
-- dropped since).
vtPushed :: Vt -> Int
vtPushed vt = vtDropped vt + Seq.length (vtScrollback vt)

-- | The answers to send to the program, oldest first; and the emulator
-- without them.
takeReplies :: Vt -> ([ByteString], Vt)
takeReplies vt = (reverse (vtReplies vt), vt {vtReplies = []})

screenRows :: Vt -> [Row]
screenRows = toList . vtScreen

-- | A row as a line: its characters (wide ones once), trailing blanks
-- trimmed.
rowLine :: Row -> Line
rowLine row = Line (T.pack (map (\(Cell c _) -> c) cells)) (runs 0 cells)
  where
    cells = filter (\(Cell c _) -> c /= '\0') (trimEnd (toList row))
    trimEnd = reverse . dropWhile (== Cell ' ' packedDefault) . reverse
    runs :: Int -> [Cell] -> [(Int, Int, PackedStyle)]
    runs _ [] = []
    runs i (Cell _ s : rest) =
      let n = 1 + length (takeWhile (\(Cell _ s') -> s' == s) rest)
       in [(i, i + n, s) | s /= packedDefault] <> runs (i + n) (drop (n - 1) rest)

blankRow :: Int -> PackedStyle -> Row
blankRow cols s = Seq.replicate cols (Cell ' ' s)

-- | Blank cells take the current background (xterm's "background colour
-- erase").
blank :: Vt -> Cell
blank vt = Cell ' ' (packStyle defaultStyle {styleBg = styleBg (vtStyle vt)})

-- * Output

-- | Take output from the program.
feed :: Text -> Vt -> Vt
feed input vt0 = go (vtPending vt0 <> input) vt0 {vtPending = ""}
  where
    go t vt = case T.uncons t of
      Nothing -> vt
      Just (c, rest)
        | c >= ' ' && c /= '\DEL' ->
            let (run, rest') = T.span (\x -> x >= ' ' && x /= '\DEL') t
             in go rest' (T.foldl' (flip printChar) vt run)
        | c == '\ESC' -> case escape rest vt of
            Just (vt', rest') -> go rest' vt'
            Nothing
              -- An unfinished sequence waits for the rest (unless it is
              -- runaway: then it is dropped).
              | T.length t > 4096 -> vt
              | otherwise -> vt {vtPending = t}
        | otherwise -> go rest (control c vt)

control :: Char -> Vt -> Vt
control c vt = case c of
  '\b' -> vt {vtCol = max 0 (vtCol vt - 1), vtWrapNext = False}
  '\t' -> vt {vtCol = min (vtCols vt - 1) ((vtCol vt `div` 8 + 1) * 8), vtWrapNext = False}
  '\n' -> lineFeed vt
  '\v' -> lineFeed vt
  '\f' -> lineFeed vt
  '\r' -> vt {vtCol = 0, vtWrapNext = False}
  '\SO' -> vt {vtShifted = True}
  '\SI' -> vt {vtShifted = False}
  _ -> vt

printChar :: Char -> Vt -> Vt
printChar c0 vt0
  | zeroWidth c = vt0
  | otherwise =
      let vt1 = if vtWrapNext vt0 && vtAutowrap vt0 then lineFeed vt0 {vtCol = 0, vtWrapNext = False} else vt0 {vtWrapNext = False}
          cols = vtCols vt1
          w = if isWide c && cols > 1 then 2 else 1
          vt2
            | w == 2 && vtCol vt1 + 1 >= cols =
                if vtAutowrap vt1
                  then lineFeed (putCells [blank vt1] vt1) {vtCol = 0}
                  else vt1 {vtCol = cols - 2}
            | otherwise = vt1
          vt3 = if vtInsert vt2 then insertBlanks w vt2 else vt2
          style = packStyle (vtStyle vt3)
          cells = Cell c style : [Cell '\0' style | w == 2]
          vt4 = putCells cells vt3
          col' = vtCol vt4 + w
       in if col' >= cols
            then vt4 {vtCol = cols - 1, vtWrapNext = True, vtLastChar = c}
            else vt4 {vtCol = col', vtLastChar = c}
  where
    graphics = if vtShifted vt0 then vtG1 vt0 else vtG0 vt0
    c = if graphics then decGraphics c0 else c0

zeroWidth :: Char -> Bool
zeroWidth c = ord c >= 0x300 && generalCategory c `elem` [NonSpacingMark, EnclosingMark, Format]

-- | Write cells at the cursor (not moving it), fixing up wide characters
-- that are cut in half.
putCells :: [Cell] -> Vt -> Vt
putCells cells vt = modifyRow (vtRow vt) write vt
  where
    col = vtCol vt
    n = length cells
    write row =
      let row1 = foldl' (\r (i, cell) -> Seq.update i cell r) row (zip [col ..] cells)
          -- The left half of a wide character whose right half was overwritten.
          row2 = case Seq.lookup col row of
            Just (Cell '\0' _) | col > 0 -> Seq.update (col - 1) (blank vt) row1
            _ -> row1
          -- The right half of a wide character whose left half was overwritten.
          row3 = case Seq.lookup (col + n) row2 of
            Just (Cell '\0' _) -> Seq.update (col + n) (blank vt) row2
            _ -> row2
       in row3

modifyRow :: Int -> (Row -> Row) -> Vt -> Vt
modifyRow r f vt = vt {vtScreen = Seq.adjust' f r (vtScreen vt)}

-- | Down a line, scrolling at the bottom of the scroll region.
lineFeed :: Vt -> Vt
lineFeed vt
  | vtRow vt == vtBottom vt = scrollUp 1 vt {vtWrapNext = False}
  | otherwise = vt {vtRow = min (vtRows vt - 1) (vtRow vt + 1), vtWrapNext = False}

reverseIndex :: Vt -> Vt
reverseIndex vt
  | vtRow vt == vtTop vt = scrollDown 1 vt
  | otherwise = vt {vtRow = max 0 (vtRow vt - 1), vtWrapNext = False}

-- | Move the scroll region's lines up; those leaving the top of the whole
-- (main) screen go to the scrollback.
scrollUp :: Int -> Vt -> Vt
scrollUp = scrollUpSaving True

scrollUpSaving :: Bool -> Int -> Vt -> Vt
scrollUpSaving save n0 vt
  | n <= 0 = vt
  | otherwise =
      let (before, rest) = Seq.splitAt top (vtScreen vt)
          (region, after) = Seq.splitAt (bottom - top + 1) rest
          (gone, kept) = Seq.splitAt n region
          region' = kept <> Seq.replicate n (blankRow (vtCols vt) (blankStyle vt))
          vt' = vt {vtScreen = before <> region' <> after}
       in if save && top == 0 && not (vtAltScreen vt) then pushScrollback (fmap rowLine gone) vt' else vt'
  where
    top = vtTop vt
    bottom = vtBottom vt
    n = min n0 (bottom - top + 1)

scrollDown :: Int -> Vt -> Vt
scrollDown n0 vt
  | n <= 0 = vt
  | otherwise =
      let (before, rest) = Seq.splitAt top (vtScreen vt)
          (region, after) = Seq.splitAt (bottom - top + 1) rest
          region' = Seq.replicate n (blankRow (vtCols vt) (blankStyle vt)) <> Seq.take (Seq.length region - n) region
       in vt {vtScreen = before <> region' <> after}
  where
    top = vtTop vt
    bottom = vtBottom vt
    n = min n0 (bottom - top + 1)

blankStyle :: Vt -> PackedStyle
blankStyle vt = let Cell _ s = blank vt in s

pushScrollback :: Seq Line -> Vt -> Vt
pushScrollback ls vt =
  let sb = vtScrollback vt <> ls
      over = max 0 (Seq.length sb - scrollbackLimit)
   in vt {vtScrollback = Seq.drop over sb, vtDropped = vtDropped vt + over}

insertBlanks :: Int -> Vt -> Vt
insertBlanks n vt = modifyRow (vtRow vt) ins vt
  where
    ins row =
      let (l, r) = Seq.splitAt (vtCol vt) row
       in Seq.take (vtCols vt) (l <> Seq.replicate n (blank vt) <> r)

deleteChars :: Int -> Vt -> Vt
deleteChars n vt = modifyRow (vtRow vt) del vt
  where
    del row =
      let (l, r) = Seq.splitAt (vtCol vt) row
          r' = Seq.drop n r
       in l <> r' <> Seq.replicate (vtCols vt - Seq.length l - Seq.length r') (blank vt)

-- | Blank columns [from, to) of a row.
eraseCols :: Int -> Int -> Int -> Vt -> Vt
eraseCols r from to vt = modifyRow r (\row -> foldl' (\acc i -> Seq.update i (blank vt) acc) row [max 0 from .. min (vtCols vt) to - 1]) vt

eraseRows :: Int -> Int -> Vt -> Vt
eraseRows from to vt =
  vt {vtScreen = foldl' (\s i -> Seq.update i (blankRow (vtCols vt) (blankStyle vt)) s) (vtScreen vt) [max 0 from .. min (vtRows vt) to - 1]}

-- * Escape sequences

-- | After an ESC: the emulator and what follows the sequence, or Nothing
-- when the sequence is not complete yet.
escape :: Text -> Vt -> Maybe (Vt, Text)
escape t vt = case T.uncons t of
  Nothing -> Nothing
  Just (c, rest) -> case c of
    '[' -> csi rest vt
    ']' -> stringUntilST rest <&&> \(body, rest') -> (osc body vt, rest')
    'P' -> stringUntilST rest <&&> \(_, rest') -> (vt, rest')
    'X' -> stringUntilST rest <&&> \(_, rest') -> (vt, rest')
    '^' -> stringUntilST rest <&&> \(_, rest') -> (vt, rest')
    '_' -> stringUntilST rest <&&> \(_, rest') -> (vt, rest')
    '(' -> designate (\g v -> v {vtG0 = g}) rest
    ')' -> designate (\g v -> v {vtG1 = g}) rest
    '*' -> designate (\_ v -> v) rest
    '+' -> designate (\_ v -> v) rest
    '#' -> T.uncons rest <&&> \(_, rest') -> (vt, rest')
    ' ' -> T.uncons rest <&&> \(_, rest') -> (vt, rest')
    '%' -> T.uncons rest <&&> \(_, rest') -> (vt, rest')
    '7' -> Just (saveCursor vt, rest)
    '8' -> Just (restoreCursor vt, rest)
    'D' -> Just (lineFeed vt, rest)
    'E' -> Just (lineFeed vt {vtCol = 0}, rest)
    'M' -> Just (reverseIndex vt, rest)
    'c' -> Just ((newVt (vtSize vt)) {vtScrollback = vtScrollback vt, vtDropped = vtDropped vt, vtTitle = vtTitle vt}, rest)
    _ -> Just (vt, rest)
  where
    designate set rest = T.uncons rest <&&> \(g, rest') -> (set (g == '0') vt, rest')
    m <&&> f = fmap f m

-- | The body of an OSC / DCS string, ended by BEL or ESC \\.
stringUntilST :: Text -> Maybe (Text, Text)
stringUntilST t =
  let (body, rest) = T.break (\c -> c == '\a' || c == '\ESC') t
   in case T.uncons rest of
        Just ('\a', rest') -> Just (body, rest')
        Just ('\ESC', rest') -> case T.uncons rest' of
          Just ('\\', rest'') -> Just (body, rest'')
          Just _ -> Just (body, rest')
          Nothing -> Nothing
        _ -> Nothing

osc :: Text -> Vt -> Vt
osc body vt = case T.breakOn ";" body of
  (n, rest)
    | n `elem` ["0", "2"] -> vt {vtTitle = T.drop 1 rest}
    | otherwise -> vt

csi :: Text -> Vt -> Maybe (Vt, Text)
csi t vt =
  let (params, rest) = T.span (\c -> c >= '0' && c <= '?') t
      (inter, rest') = T.span (\c -> c >= ' ' && c <= '/') rest
   in case T.uncons rest' of
        Nothing -> Nothing
        Just (final, rest'')
          | final >= '@' && final <= '~' -> Just (dispatch params inter final vt, rest'')
          -- A control character inside a sequence is done on the spot.
          | otherwise -> Just (control final vt, rest'')

dispatch :: Text -> Text -> Char -> Vt -> Vt
dispatch params inter final vt = case (prefix, inter, final) of
  ("", "", _) -> plain final
  ("?", "", 'h') -> foldl' (privateMode True) vt args
  ("?", "", 'l') -> foldl' (privateMode False) vt args
  (">", "", 'c') -> reply "\ESC[>0;0;0c" vt
  _ -> vt
  where
    (prefix, body) = T.span (`elem` ['?', '>', '=', '<']) params
    args = map (fromMaybe 0 . readMaybe . T.unpack . T.takeWhile isDigit) (T.splitOn ";" body)
    arg i d = case drop i args of
      (n : _) | n > 0 -> n
      _ -> d
    n1 = arg 0 1
    rows = vtRows vt
    cols = vtCols vt
    row = vtRow vt
    col = vtCol vt
    moved v = v {vtWrapNext = False}
    -- Up / down stop at the scroll region's edge when starting inside it.
    upTo = if row >= vtTop vt then vtTop vt else 0
    downTo = if row <= vtBottom vt then vtBottom vt else rows - 1
    plain = \case
      '@' -> insertBlanks n1 vt
      'A' -> moved vt {vtRow = max upTo (row - n1)}
      'B' -> moved vt {vtRow = min downTo (row + n1)}
      'e' -> moved vt {vtRow = min downTo (row + n1)}
      'C' -> moved vt {vtCol = min (cols - 1) (col + n1)}
      'a' -> moved vt {vtCol = min (cols - 1) (col + n1)}
      'D' -> moved vt {vtCol = max 0 (col - n1)}
      'E' -> moved vt {vtRow = min downTo (row + n1), vtCol = 0}
      'F' -> moved vt {vtRow = max upTo (row - n1), vtCol = 0}
      'G' -> moved vt {vtCol = clamp 0 (cols - 1) (n1 - 1)}
      '`' -> moved vt {vtCol = clamp 0 (cols - 1) (n1 - 1)}
      'H' -> goto (arg 0 1) (arg 1 1)
      'f' -> goto (arg 0 1) (arg 1 1)
      'd' -> goto n1 (col + 1)
      'J' -> case arg 0 0 of
        0 -> eraseRows (row + 1) rows (eraseCols row col cols vt)
        1 -> eraseRows 0 row (eraseCols row 0 (col + 1) vt)
        2 -> eraseRows 0 rows vt
        3 -> vt {vtScrollback = Seq.empty, vtDropped = vtPushed vt}
        _ -> vt
      'K' -> case arg 0 0 of
        0 -> eraseCols row col cols vt
        1 -> eraseCols row 0 (col + 1) vt
        2 -> eraseCols row 0 cols vt
        _ -> vt
      'L' | inRegion -> (scrollDown n1 vt {vtTop = row}) {vtTop = vtTop vt, vtCol = 0}
      'M' | inRegion -> (scrollUpNoSave n1 vt {vtTop = row}) {vtTop = vtTop vt, vtCol = 0}
      'P' -> deleteChars n1 vt
      'X' -> eraseCols row col (col + n1) vt
      'S' -> scrollUpNoSave n1 vt
      'T' -> scrollDown n1 vt
      'b' -> foldl' (flip printChar) vt (replicate (min 10000 n1) (vtLastChar vt))
      'r' ->
        let top = arg 0 1 - 1
            bottom = min rows (arg 1 rows) - 1
         in if top < bottom
              then moved vt {vtTop = top, vtBottom = bottom, vtRow = if vtOrigin vt then top else 0, vtCol = 0}
              else vt
      's' -> saveCursor vt
      'u' -> restoreCursor vt
      'm' -> vt {vtStyle = sgr params (vtStyle vt)}
      'h' -> foldl' (ansiMode True) vt args
      'l' -> foldl' (ansiMode False) vt args
      'n' -> case arg 0 0 of
        5 -> reply "\ESC[0n" vt
        6 ->
          let r = if vtOrigin vt then row - vtTop vt else row
           in reply (BC.pack ("\ESC[" <> show (r + 1) <> ";" <> show (col + 1) <> "R")) vt
        _ -> vt
      'c' -> reply "\ESC[?1;2c" vt
      _ -> vt
    inRegion = row >= vtTop vt && row <= vtBottom vt
    goto r c =
      let r' = if vtOrigin vt then clamp (vtTop vt) (vtBottom vt) (vtTop vt + r - 1) else clamp 0 (rows - 1) (r - 1)
       in moved vt {vtRow = r', vtCol = clamp 0 (cols - 1) (c - 1)}
    -- Deleting lines does not put them in the scrollback.
    scrollUpNoSave = scrollUpSaving False

reply :: ByteString -> Vt -> Vt
reply bytes vt = vt {vtReplies = bytes : vtReplies vt}

clamp :: Int -> Int -> Int -> Int
clamp lo hi = max lo . min hi

ansiMode :: Bool -> Vt -> Int -> Vt
ansiMode on vt = \case
  4 -> vt {vtInsert = on}
  _ -> vt

privateMode :: Bool -> Vt -> Int -> Vt
privateMode on vt = \case
  1 -> vt {vtAppCursor = on}
  6 -> vt {vtOrigin = on, vtRow = if on then vtTop vt else 0, vtCol = 0, vtWrapNext = False}
  7 -> vt {vtAutowrap = on}
  25 -> vt {vtCursorVisible = on}
  47 -> altScreen on False vt
  1047 -> altScreen on True vt
  1048 -> if on then saveCursor vt else restoreCursor vt
  1049
    | on -> altScreen True True (saveCursor vt)
    | otherwise -> restoreCursor (altScreen False True vt)
  2004 -> vt {vtBracketedPaste = on}
  _ -> vt

-- | Switch to the alternate screen (blank), or back to the main one.
altScreen :: Bool -> Bool -> Vt -> Vt
altScreen on clear vt = case (on, vtMain vt) of
  (True, Nothing) ->
    vt {vtMain = Just (vtScreen vt), vtScreen = Seq.replicate (vtRows vt) (blankRow (vtCols vt) packedDefault)}
  (True, Just _)
    | clear -> vt {vtScreen = Seq.replicate (vtRows vt) (blankRow (vtCols vt) packedDefault)}
    | otherwise -> vt
  (False, Just mainScreen) -> vt {vtMain = Nothing, vtScreen = mainScreen}
  (False, Nothing) -> vt

saveCursor :: Vt -> Vt
saveCursor vt = vt {vtSaved = Just (Cursor (vtRow vt) (vtCol vt) (vtStyle vt) (vtG0 vt))}

restoreCursor :: Vt -> Vt
restoreCursor vt = case vtSaved vt of
  Nothing -> vt {vtRow = 0, vtCol = 0, vtWrapNext = False}
  Just (Cursor r c s g) ->
    vt
      { vtRow = clamp 0 (vtRows vt - 1) r
      , vtCol = clamp 0 (vtCols vt - 1) c
      , vtStyle = s
      , vtG0 = g
      , vtWrapNext = False
      }

-- | Select Graphic Rendition: change the style text is written in.
sgr :: Text -> Style -> Style
sgr params style0 = go (map (T.splitOn ":") (T.splitOn ";" params)) style0
  where
    num :: Text -> Int
    num = fromMaybe 0 . readMaybe . T.unpack
    go [] s = s
    go (group : rest) s = case map num group of
      [] -> go rest defaultStyle
      code : subs -> case code of
        0 -> go rest defaultStyle
        1 -> go rest s {styleBold = True}
        2 -> go rest s {styleDim = True}
        3 -> go rest s {styleItalic = True}
        4 -> go rest s {styleUnderline = underlineKind subs}
        7 -> go rest s {styleReverse = True}
        9 -> go rest s {styleStrike = True}
        21 -> go rest s {styleUnderline = UnderlineDouble}
        22 -> go rest s {styleBold = False, styleDim = False}
        23 -> go rest s {styleItalic = False}
        24 -> go rest s {styleUnderline = NoUnderline}
        27 -> go rest s {styleReverse = False}
        29 -> go rest s {styleStrike = False}
        39 -> go rest s {styleFg = DefaultColor}
        49 -> go rest s {styleBg = DefaultColor}
        59 -> go rest s {styleUnderlineColor = DefaultColor}
        38 -> extended s subs rest (\c -> s {styleFg = c})
        48 -> extended s subs rest (\c -> s {styleBg = c})
        58 -> extended s subs rest (\c -> s {styleUnderlineColor = c})
        n
          | n >= 30 && n <= 37 -> go rest s {styleFg = Ansi (n - 30)}
          | n >= 40 && n <= 47 -> go rest s {styleBg = Ansi (n - 40)}
          | n >= 90 && n <= 97 -> go rest s {styleFg = Ansi (n - 90 + 8)}
          | n >= 100 && n <= 107 -> go rest s {styleBg = Ansi (n - 100 + 8)}
          | otherwise -> go rest s
    underlineKind = \case
      [] -> UnderlineLine
      (0 : _) -> NoUnderline
      (2 : _) -> UnderlineDouble
      (3 : _) -> UnderlineCurl
      (4 : _) -> UnderlineDotted
      (5 : _) -> UnderlineDashed
      _ -> UnderlineLine
    -- 38;5;n and 38;2;r;g;b take the next parameters; the colon forms
    -- (38:5:n, 38:2:[space]:r:g:b) have them inside.
    extended s subs rest set = case subs of
      (5 : n : _) -> go rest (set (indexed n))
      [2, r, g, b] -> go rest (set (rgb r g b))
      (2 : _ : r : g : b : _) -> go rest (set (rgb r g b))
      [] -> case map (map num) rest of
        ([5] : [n] : _) -> go (drop 2 rest) (set (indexed n))
        ([2] : [r] : [g] : [b] : _) -> go (drop 4 rest) (set (rgb r g b))
        _ -> go rest s
      _ -> go rest s
    indexed n = if n < 16 then Ansi n else Indexed (n .&. 0xff)
    rgb r g b = Rgb (clamp 0 255 r) (clamp 0 255 g) (clamp 0 255 b)

-- | DEC special graphics: line drawing.
decGraphics :: Char -> Char
decGraphics c = case c of
  '`' -> '◆'
  'a' -> '▒'
  'f' -> '°'
  'g' -> '±'
  'j' -> '┘'
  'k' -> '┐'
  'l' -> '┌'
  'm' -> '└'
  'n' -> '┼'
  'o' -> '⎺'
  'p' -> '⎻'
  'q' -> '─'
  'r' -> '⎼'
  's' -> '⎽'
  't' -> '├'
  'u' -> '┤'
  'v' -> '┴'
  'w' -> '┬'
  'x' -> '│'
  'y' -> '≤'
  'z' -> '≥'
  '{' -> 'π'
  '|' -> '≠'
  '}' -> '£'
  '~' -> '·'
  _ -> c

-- * Resizing

-- | A new size (rows, columns). Rows are cut or padded (no reflow); when
-- the screen gets shorter, lines go from the top into the scrollback so
-- the cursor stays on it, and blank ones from the bottom first.
resize :: (Int, Int) -> Vt -> Vt
resize (rows0, cols0) vt
  | (rows, cols) == vtSize vt = vt
  | otherwise =
      let fitCols = fmap fitRow
          fitRow row = Seq.take cols row <> Seq.replicate (cols - Seq.length row) (Cell ' ' packedDefault)
          screen = fitCols (vtScreen vt)
          -- Blank rows below the cursor go first.
          blanks = length (takeWhile isBlankRow (reverse (drop (vtRow vt + 1) (toList screen))))
          excess = max 0 (vtRows vt - rows)
          fromBottom = min excess blanks
          fromTop = excess - fromBottom
          shrunk = Seq.drop fromTop (Seq.take (vtRows vt - fromBottom) screen)
          grown = shrunk <> Seq.replicate (rows - Seq.length shrunk) (blankRow cols packedDefault)
          gone = fmap rowLine (Seq.take fromTop screen)
          vt' =
            vt
              { vtRows = rows
              , vtCols = cols
              , vtScreen = grown
              , vtMain = fmap (resizeScreen rows cols . fitCols) (vtMain vt)
              , vtRow = clamp 0 (rows - 1) (vtRow vt - fromTop)
              , vtCol = clamp 0 (cols - 1) (vtCol vt)
              , vtWrapNext = False
              , vtTop = 0
              , vtBottom = rows - 1
              }
       in if vtAltScreen vt || fromTop == 0 then vt' else pushScrollback gone vt'
  where
    rows = max 1 rows0
    cols = max 1 cols0
    isBlankRow = all (\(Cell ch _) -> ch == ' ')
    resizeScreen r c s = Seq.take r s <> Seq.replicate (r - Seq.length s) (blankRow c packedDefault)
