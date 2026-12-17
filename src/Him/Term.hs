-- | The on-board terminal's state (ADR terminal): the emulator ("Him.Vt")
-- and how its scrollback and screen are kept in the document's buffer, so
-- the output can be moved over, searched and yanked like any text. Also
-- the bytes keys and pastes are sent to the shell as.
module Him.Term
  ( TermState
  , tsVt
  , tsShell
  , tsExited
  , newTermState
  , termName
  , termFeed
  , termResize
  , termExited
  , termRestarted
  , termReturn
  , termSetReturn
  , termPid
  , termSetPid
  , termPathsAt
  , termSync
  , termCursor
  , termScreenTop
  , termLineStyles
  , encodeKey
  , pasteBytes
  ) where

import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BC
import Data.Char (isAsciiLower, isAsciiUpper, isDigit, isSpace, ord)
import Data.Foldable (toList)
import Data.Maybe (fromMaybe)
import Data.Sequence (Seq)
import Data.Sequence qualified as Seq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf8)
import Him.Buffer (Buffer)
import Him.Buffer qualified as B
import Him.Key (Key (..), KeyCode (..), Modifier (..))
import Him.Position (Pos (..))
import Him.Style (PackedStyle, packedDefault)
import Him.Vt (Cell (..), Line (..), Vt)
import Him.Vt qualified as Vt

data TermState = TermState
  { tsVt :: !Vt
  , -- | The shell's name (for the buffer's name).
    tsShell :: !Text
  , -- | Why the shell ended, once it has.
    tsExited :: !(Maybe Text)
  , -- | The buffer's first line is this line of all that scrolled off.
    tsBase :: !Int
  , -- | Scrolled-off lines up to this one are in the buffer (the screen
    -- follows them).
    tsPushed :: !Int
  , -- | The colours of each line of the buffer.
    tsStyles :: !(Seq [(Int, Int, PackedStyle)])
  , -- | Bumped on every change, so comparing two states is cheap.
    tsSerial :: !Int
  , -- | The window to go back to (@space t@ from the terminal).
    tsReturn :: !(Maybe Int)
  , -- | The shell's process id, once it runs.
    tsPid :: !(Maybe Int)
  }

-- | Documents are compared (e.g. to see whether anything changed); the
-- whole scrollback is not.
instance Eq TermState where
  a == b = tsSerial a == tsSerial b && tsExited a == tsExited b && tsShell a == tsShell b

instance Show TermState where
  show ts = "TermState " <> show (tsShell ts) <> " " <> show (tsSerial ts)

newTermState :: Text -> (Int, Int) -> TermState
newTermState shell size = TermState (Vt.newVt size) shell Nothing 0 0 (Seq.singleton []) 0 Nothing Nothing

-- | The buffer's name: the title the shell set, else the shell's name.
termName :: TermState -> Text
termName ts =
  "[terminal: "
    <> (if T.null title then tsShell ts else title)
    <> maybe "" (const " (exited)") (tsExited ts)
    <> "]"
  where
    title = T.strip (Vt.vtTitle (tsVt ts))

-- | Take the shell's output; the answers it asked for go back to it.
termFeed :: Text -> TermState -> (TermState, [ByteString])
termFeed t ts =
  let (replies, vt) = Vt.takeReplies (Vt.feed t (tsVt ts))
   in (ts {tsVt = vt, tsSerial = tsSerial ts + 1}, replies)

-- | A new size (rows, columns); whether it changed.
termResize :: (Int, Int) -> TermState -> Maybe TermState
termResize size ts
  | Vt.vtSize (tsVt ts) == size' = Nothing
  | otherwise = Just ts {tsVt = Vt.resize size' (tsVt ts), tsSerial = tsSerial ts + 1}
  where
    size' = (max 1 (fst size), max 2 (snd size))

termExited :: Text -> TermState -> TermState
termExited why ts = ts {tsExited = Just why, tsSerial = tsSerial ts + 1}

-- | A new shell (of a name) runs in it.
termRestarted :: Text -> TermState -> TermState
termRestarted shell ts = ts {tsExited = Nothing, tsShell = shell, tsPid = Nothing, tsSerial = tsSerial ts + 1}

termReturn :: TermState -> Maybe Int
termReturn = tsReturn

termSetReturn :: Maybe Int -> TermState -> TermState
termSetReturn w ts = ts {tsReturn = w}

termPid :: TermState -> Maybe Int
termPid = tsPid

termSetPid :: Int -> TermState -> TermState
termSetPid pid ts = ts {tsPid = Just pid}

-- | The paths the word at a column of a line of output may name, the
-- likeliest first, each with the line and column it points at (1-based)
-- if it ends in @:line@ or @:line:column@ (as compilers' messages do).
-- Quotes, brackets and trailing punctuation are tried without, and
-- @a/@ / @b/@ (a diff's sides) without the prefix.
termPathsAt :: Int -> Text -> [(FilePath, Maybe (Int, Int))]
termPathsAt col line
  | T.null word = []
  | otherwise = dedupe (concatMap located (dedupe (concatMap prefixes (trims word))))
  where
    (before, after) = T.splitAt col line
    stop c = isSpace c || c `elem` ("\"'`<>|" :: String)
    word
      | maybe True (stop . fst) (T.uncons after) = T.empty
      | otherwise = T.takeWhileEnd (not . stop) before <> T.takeWhile (not . stop) after
    trims w =
      [ w
      , T.dropWhileEnd (`elem` (".,;)]}*@=" :: String)) w
      , T.dropWhile (`elem` ("([{" :: String)) (T.dropWhileEnd (`elem` (".,;:)]}*@=" :: String)) w)
      ]
    prefixes w = w : [rest | Just rest <- [T.stripPrefix "a/" w, T.stripPrefix "b/" w]]
    located w = case reverse (dropEmptyLast (T.splitOn ":" w)) of
      c : l : rest@(_ : _) | number c, number l -> [(path rest, Just (num l, num c)), plain]
      l : rest@(_ : _) | number l -> [(path rest, Just (num l, 1)), plain]
      _ : _ : _ -> [plain, (T.unpack (T.takeWhile (/= ':') w), Nothing)]
      _ -> [plain]
      where
        plain = (T.unpack w, Nothing)
    dropEmptyLast ps = case reverse ps of
      "" : rest@(_ : _) -> reverse rest
      _ -> ps
    path = T.unpack . T.intercalate ":" . reverse
    number t = not (T.null t) && T.all isDigit t
    num t = read (T.unpack t)
    dedupe :: (Eq a) => [a] -> [a]
    dedupe = foldr (\x acc -> x : filter (/= x) acc) []

-- | The buffer's line where the screen starts.
termScreenTop :: TermState -> Int
termScreenTop ts = tsPushed ts - tsBase ts

-- | Bring the buffer up to date with the emulator: what scrolled off since
-- is added, the screen replaced, and lines gone from the scrollback taken
-- off the top (their number is returned, to move cursors and views up).
termSync :: TermState -> Buffer -> (TermState, Buffer, Int)
termSync ts buf =
  let vt = tsVt ts
      kept = termScreenTop ts
      firstNew = max (tsPushed ts) (Vt.vtDropped vt)
      added = toList (Seq.drop (firstNew - Vt.vtDropped vt) (Vt.vtScrollback vt))
      new = added <> screenLines vt
      buf1 = B.replaceLines kept (B.lineCount buf) (map lineText new) buf
      styles1 = Seq.take kept (tsStyles ts) <> Seq.fromList (map lineStyles new)
      dropped = max 0 (min kept (Vt.vtDropped vt - tsBase ts))
      buf2 = if dropped > 0 then B.replaceLines 0 dropped [] buf1 else buf1
   in ( ts
          { tsBase = max (tsBase ts) (Vt.vtDropped vt)
          , tsPushed = Vt.vtPushed vt
          , tsStyles = Seq.drop dropped styles1
          }
      , buf2
      , dropped
      )

-- | The screen's rows down to the last one written (or the cursor's); the
-- cursor's row reaches the cursor (the space after a prompt).
screenLines :: Vt -> [Line]
screenLines vt =
  [ if i == row then padTo (cursorIndex vt) l else l
  | (i, l) <- zip [0 ..] (take (lastRow + 1) rows)
  ]
  where
    rows = map Vt.rowLine (Vt.screenRows vt)
    (row, _) = Vt.vtCursor vt
    written = [i | (i, l) <- zip [0 :: Int ..] rows, not (T.null (lineText l))]
    lastRow = maximum (row : written)
    padTo n (Line t s) = Line (t <> T.replicate (n - T.length t) " ") s

-- | The cursor's column as a character index on its row (wide characters
-- take two columns but are one character).
cursorIndex :: Vt -> Int
cursorIndex vt =
  let (row, col) = Vt.vtCursor vt
   in case drop row (Vt.screenRows vt) of
        r : _ -> length [() | Cell c _ <- take col (toList r), c /= '\0']
        [] -> col

-- | Where the terminal's cursor is in the buffer.
termCursor :: TermState -> Pos
termCursor ts = Pos (termScreenTop ts + fst (Vt.vtCursor (tsVt ts))) (cursorIndex (tsVt ts))

-- | The colours of a buffer line.
termLineStyles :: TermState -> Int -> [(Int, Int, PackedStyle)]
termLineStyles ts l = filter (\(_, _, s) -> s /= packedDefault) (fromMaybe [] (Seq.lookup l (tsStyles ts)))

-- | What a terminal sends for a key (xterm's encoding); the emulator says
-- whether the cursor keys are in application mode.
encodeKey :: Vt -> Key -> ByteString
encodeKey vt (Key code mods) = case code of
  KChar c
    | ctrl, Just b <- ctrlByte c -> altPrefix (BS.singleton b)
    | otherwise -> altPrefix (encodeUtf8 (T.singleton c))
  KEnter -> altPrefix "\r"
  KTab
    | shift -> "\ESC[Z"
    | otherwise -> altPrefix "\t"
  KBackspace
    | ctrl -> altPrefix "\b"
    | otherwise -> altPrefix "\DEL"
  KEsc -> altPrefix "\ESC"
  KUp -> cursorKey 'A'
  KDown -> cursorKey 'B'
  KRight -> cursorKey 'C'
  KLeft -> cursorKey 'D'
  KHome -> cursorKey 'H'
  KEnd -> cursorKey 'F'
  KInsert -> tilde 2
  KDelete -> tilde 3
  KPageUp -> tilde 5
  KPageDown -> tilde 6
  KF n
    | n >= 1 && n <= 4 ->
        let c = "PQRS" !! (n - 1)
         in if modifier == 1 then BC.pack ['\ESC', 'O', c] else BC.pack ("\ESC[1;" <> show modifier <> [c])
    | otherwise -> maybe "" tilde (lookup n (zip [5 ..] [15, 17, 18, 19, 20, 21, 23, 24]))
  where
    ctrl = Set.member Ctrl mods
    shift = Set.member Shift mods
    alt = Set.member Alt mods
    altPrefix b = if alt then "\ESC" <> b else b
    modifier = 1 + (if shift then 1 else 0) + (if alt then 2 else 0) + (if ctrl then 4 else 0) :: Int
    cursorKey c
      | modifier /= 1 = BC.pack ("\ESC[1;" <> show modifier <> [c])
      | Vt.vtAppCursor vt = BC.pack ['\ESC', 'O', c]
      | otherwise = BC.pack ['\ESC', '[', c]
    tilde :: Int -> ByteString
    tilde n = BC.pack ("\ESC[" <> show n <> (if modifier /= 1 then ";" <> show modifier else "") <> "~")
    ctrlByte c
      | isAsciiLower c || isAsciiUpper c = Just (fromIntegral (ord c `mod` 32))
      | c == ' ' || c == '@' || c == '2' = Just 0
      | c `elem` ("[3" :: String) = Just 27
      | c `elem` ("\\4" :: String) = Just 28
      | c `elem` ("]5" :: String) = Just 29
      | c `elem` ("^6" :: String) = Just 30
      | c `elem` ("_7-/" :: String) = Just 31
      | c == '8' || c == '?' = Just 127
      | otherwise = Nothing

-- | Pasted text as the shell should get it: lines end in a carriage
-- return (as typed), bracketed when the shell asked for that (so it does
-- not run each line).
pasteBytes :: Vt -> Text -> ByteString
pasteBytes vt t
  | Vt.vtBracketedPaste vt = "\ESC[200~" <> body <> "\ESC[201~"
  | otherwise = body
  where
    body = encodeUtf8 (T.replace "\n" "\r" (T.replace "\r\n" "\n" (T.filter (/= '\ESC') t)))
