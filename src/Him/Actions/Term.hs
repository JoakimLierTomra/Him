-- | The on-board terminal (ADR terminal): the user's shell (@$SHELL@) in
-- a buffer, in a window beside the current one. Typing mode ('Terminal')
-- sends every key to the shell; @esc@ (or @C-q@, which a full-screen
-- program does not get either) goes back to normal mode, where the output
-- is text to move over, search and yank. @i@, @a@ (…) type again, @p@
-- pastes into the shell, @ret@ on a path cds to it or opens it, and
-- @space t@ goes to the terminal and back.
module Him.Actions.Term
  ( termPlugin
  , termKey
  , termPaste
  ) where

import Control.Exception (IOException, try)
import Control.Monad (forM_, when)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.State.Strict (get, gets, modify')
import Data.ByteString (ByteString)
import Data.IntMap.Strict qualified as IntMap
import Data.List (find, findIndex)
import Data.Map.Strict qualified as Map
import Data.Char (isAlphaNum)
import Data.Maybe (fromMaybe, isJust, isNothing, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf8)
import Him.Action
import Him.Actions.File (openFile)
import Him.Actions.Jump (jumping)
import Him.Buffer qualified as Buffer
import Him.Config (Plugin (..), plugin)
import Him.Document (DocKind (..), Document (..), clampSelection, newDocument)
import Him.Editor
import Him.EditorM
import Him.Effect (Effect (..), JobResult (..))
import Him.Ex (ExArgs (..), ExCommand (..))
import Him.Key (Key)
import Him.Mode (Mode (..))
import Him.Position (Pos (..))
import Him.PluginEvent qualified as PE
import Him.Selection (Range (..), mapRanges, point, primary, single)
import Him.Term
import Him.View (View (..))
import Him.Vt qualified as Vt
import Him.Window (Axis (..), Box (..), Window (..), leaves)
import System.Directory (doesDirectoryExist, doesFileExist, getCurrentDirectory, getHomeDirectory, getSymbolicLinkTarget)
import System.Environment (lookupEnv)
import System.FilePath (takeFileName, (</>))

termPlugin :: Plugin
termPlugin =
  (plugin "terminal" "A shell in a window beside the file (space t): type into it, or move over its output in normal mode")
    { plActions = actions
    , plBindings =
        Map.fromList
          [ (Normal, [("space t", "terminal_toggle")])
          , (Terminal, [("esc", "terminal_escape"), ("C-q", "terminal_leave")])
          , (TerminalNormal, ("ret", "terminal_enter") : [(k, "terminal_type") | k <- ["i", "a", "I", "A", "o", "O"]])
          ]
    , plExCommands = exCommands
    , plHousekeeping = housekeep
    , plJobResult = applyResult
    , plEvent = \case
        PE.BufferClosed i -> request (TermStop i)
        _ -> pure ()
    , plDisable = do
        ids <- gets (map docId . filter (isJust . termOf) . allDocuments)
        mapM_ (request . TermStop) ids
        mapM_ (\i -> modify' (modifyDocument i (withTerm (termExited "the terminal plugin was switched off")))) ids
        leaveIfNotTyping
    }

actions :: [Action]
actions =
  [ simple "terminal_open" GMisc "Open a new terminal beside the window, and type into it" (openTerminal Beside)
  , simple "terminal_toggle" GMisc "Go to the terminal (opening one beside the window), or back from it" toggle
  , simple "terminal_type" GMisc "Type into the terminal (at its prompt)" typeMode
  , simple "terminal_enter" GMisc "On a directory in the output, cd to it; on a file (file:line:col too), open it; else type at the prompt" enter
  , simple "terminal_leave" GMisc "Stop typing into the terminal: normal mode, to move over its output" (setMode Normal)
  , simple "terminal_escape" GMisc "Stop typing into the terminal, or send esc to a full-screen program" escape
  ]

exCommands :: [ExCommand]
exCommands =
  [ ExCommand ["terminal", "term"] "Open a terminal: beside the window (default), below it, or here" (NameArgs ["beside", "below", "here"]) $ \case
      [] -> openTerminal Beside
      ["beside"] -> openTerminal Beside
      ["below"] -> openTerminal Stacked
      ["here"] -> openHere
      _ -> failWith "usage: :terminal [beside|below|here]"
  , ExCommand ["terminal-restart"] "Start the terminal's shell again" NoArgs $ \_ ->
      withFocusedTerm $ \d _ -> restart d
  , ExCommand ["terminal-stop"] "Hang up the terminal's shell" NoArgs $ \_ ->
      withFocusedTerm $ \d _ -> request (TermStop (docId d))
  ]

termOf :: Document -> Maybe TermState
termOf d = case docKind d of
  TermDoc ts -> Just ts
  _ -> Nothing

withTerm :: (TermState -> TermState) -> Document -> Document
withTerm f d = case docKind d of
  TermDoc ts -> d {docKind = TermDoc (f ts)}
  _ -> d

withFocusedTerm :: (Document -> TermState -> EditorM ()) -> EditorM ()
withFocusedTerm k = do
  d <- getDoc
  case termOf d of
    Just ts -> k d ts
    Nothing -> failWith "not a terminal (:terminal opens one)"

-- | The shell to run, and its name.
userShell :: IO (FilePath, Text)
userShell = do
  shell <- maybe "/bin/sh" (\s -> if null s then "/bin/sh" else s) <$> lookupEnv "SHELL"
  pure (shell, T.pack (takeFileName shell))

-- | A window's text area: (rows, columns). A terminal has no gutter.
textSize :: Box -> (Int, Int)
textSize b = (max 1 (boxHeight b - 1), max 2 (boxWidth b))

-- | The size of the window that shows a document (the focused one first).
shownSize :: Int -> Editor -> Maybe (Int, Int)
shownSize i ed = listToMaybe [textSize b | (w, b) <- windowBoxes ed, Just w == shown]
  where
    shown
      | docId (edDoc ed) == i = Just (edFocus ed)
      | otherwise = listToMaybe [w | (w, win) <- IntMap.toList (edWindows ed), winDoc win == i]

-- | A new terminal in a new window, typed into.
openTerminal :: Axis -> EditorM ()
openTerminal axis = do
  from <- gets edFocus
  modify' (splitWindow axis)
  startIn (Just from)

-- | A new terminal in this window.
openHere :: EditorM ()
openHere = startIn Nothing

startIn :: Maybe Int -> EditorM ()
startIn returnTo = do
  (shell, name) <- liftIO userShell
  size0 <- gets (\ed -> fromMaybe (24, 80) (lookup (edFocus ed) [(w, textSize b) | (w, b) <- windowBoxes ed]))
  let doc = (newDocument Nothing Buffer.empty) {docKind = TermDoc (termSetReturn returnTo (newTermState name size0))}
  modify' (openBuffer doc)
  i <- gets (docId . edDoc)
  request (TermStart i shell "" size0)
  setMode Terminal

-- | @space t@: from a terminal back to the window it was opened (or
-- toggled) from; else to the terminal, shown beside if it is not, and
-- typed into.
toggle :: EditorM ()
toggle = do
  ed <- get
  case termOf (edDoc ed) of
    Just ts -> do
      setMode Normal
      let others = filter (/= edFocus ed) (leaves (edLayout ed))
      case [w | Just w <- [termReturn ts], w `elem` others] <> others of
        w : _ -> modify' (focusWindow w)
        [] -> info "no other window"
    Nothing -> case find (isJust . termOf) (allDocuments ed) of
      Nothing -> openTerminal Beside
      Just d -> do
        let from = edFocus ed
        case windowShowing (docId d) ed of
          Just w -> modify' (focusWindow w)
          Nothing -> modify' (showBuffer (docId d) . splitWindow Beside)
        modify' (modifyDocument (docId d) (withTerm (termSetReturn (Just from))))
        typeMode
  where
    showBuffer i e = maybe e (`gotoBuffer` e) (findIndex ((== i) . docId) (allDocuments e))

-- | Into typing mode (the shell is started again if it ended).
typeMode :: EditorM ()
typeMode = withFocusedTerm $ \d ts -> do
  when (isJust (tsExited ts)) (restart d)
  setMode Terminal
  follow

restart :: Document -> EditorM ()
restart d = do
  (shell, name) <- liftIO userShell
  let size = maybe (24, 80) (Vt.vtSize . tsVt) (termOf d)
  modify' (modifyDocument (docId d) (withTerm (termRestarted name)))
  request (TermStart (docId d) shell "" size)

-- | @ret@ in the output: the path under the cursor (resolved in the
-- shell's working directory) is cd'ed to if it is a directory, or opened
-- if it is a file; anywhere else, typing at the prompt.
enter :: EditorM ()
enter = withFocusedTerm $ \d ts -> do
  let Pos line col = rangeHead (primary (docSelection d))
      candidates = termPathsAt col (Buffer.lineAt line (docBuffer d))
  cwd <- liftIO (shellDirectory ts)
  found <- liftIO (firstExisting cwd candidates)
  case found of
    Just (Right (typed, dir))
      | isNothing (tsExited ts) && not (Vt.vtAltScreen (tsVt ts)) -> do
          -- C-u clears what was typed at the prompt first.
          sendBytes (docId d) (encodeUtf8 ("\NAKcd " <> shellWord typed dir <> "\r"))
          typeMode
    Just (Left (file, at)) -> openFrom ts file at
    _ -> typeMode

-- | The shell's working directory (on Linux; else the editor's).
shellDirectory :: TermState -> IO FilePath
shellDirectory ts = do
  here <- getCurrentDirectory
  case termPid ts of
    Nothing -> pure here
    Just pid -> either (const here) id <$> try @IOException (getSymbolicLinkTarget ("/proc/" <> show pid <> "/cwd"))

-- | The first candidate that exists: a directory (as written, and its
-- full path), or a file (its full path, and where in it).
firstExisting :: FilePath -> [(FilePath, Maybe (Int, Int))] -> IO (Maybe (Either (FilePath, Maybe (Int, Int)) (FilePath, FilePath)))
firstExisting cwd = \case
  [] -> pure Nothing
  (p, at) : rest -> do
    full <- expand p
    isDir <- doesDirectoryExist full
    isFile <- doesFileExist full
    if isDir && isNothing at
      then pure (Just (Right (p, full)))
      else if isFile then pure (Just (Left (full, at))) else firstExisting cwd rest
  where
    expand p = case p of
      "~" -> getHomeDirectory
      '~' : '/' : rest -> (</> rest) <$> getHomeDirectory
      _ -> pure (cwd </> p)

-- | A path as the shell reads it: as written if it needs no quoting,
-- else its full path quoted.
shellWord :: FilePath -> FilePath -> Text
shellWord typed full
  | all plainChar typed = T.pack typed
  | otherwise = "'" <> T.replace "'" "'\\''" (T.pack full) <> "'"
  where
    plainChar c = isAlphaNum c || c `elem` ("/._-+,=%@" :: String) || (c == '~' && take 1 typed == "~")

-- | Open a file in the window the terminal was opened from (or another
-- one; else this one), at a line and column.
openFrom :: TermState -> FilePath -> Maybe (Int, Int) -> EditorM ()
openFrom ts file at = do
  ed <- get
  setMode Normal
  let others = filter (/= edFocus ed) (leaves (edLayout ed))
  case [w | Just w <- [termReturn ts], w `elem` others] <> others of
    w : _ -> modify' (focusWindow w)
    [] -> pure ()
  jumping (openFile file)
  forM_ at $ \(l, c) ->
    modifyDoc (\doc -> doc {docSelection = clampSelection (docBuffer doc) (single (point (Pos (l - 1) (c - 1))))})

-- | @esc@: a full-screen program (on the alternate screen) gets it;
-- otherwise typing stops.
escape :: EditorM ()
escape =
  getDoc >>= \d -> case termOf d of
    Just ts | Vt.vtAltScreen (tsVt ts) -> sendBytes (docId d) "\ESC"
    _ -> setMode Normal

sendBytes :: Int -> ByteString -> EditorM ()
sendBytes i bytes = request (TermSend i bytes)

-- | A key typed in a terminal (every key the terminal mode does not bind).
termKey :: Key -> EditorM ()
termKey key =
  getDoc >>= \d -> forM_ (termOf d) $ \ts ->
    if isJust (tsExited ts)
      then info "the shell has ended (i starts it again)"
      else sendBytes (docId d) (encodeKey (tsVt ts) key)

-- | Text pasted (or put from a register) into a terminal: it goes to the
-- shell, and typing goes on there.
termPaste :: Text -> EditorM ()
termPaste txt =
  getDoc >>= \d -> forM_ (termOf d) $ \ts -> do
    sendBytes (docId d) (pasteBytes (tsVt ts) txt)
    setMode Terminal
    follow

-- | In typing mode, the cursor is the terminal's and the view its screen.
follow :: EditorM ()
follow = do
  ed <- get
  forM_ (termOf (edDoc ed)) $ \ts ->
    when (edMode ed == Terminal) $ do
      let height = maybe (fst (Vt.vtSize (tsVt ts))) fst (shownSize (docId (edDoc ed)) ed)
      modifyDoc (\d -> d {docSelection = single (point (termCursor ts))})
      modify' (\e -> e {edView = (edView e) {viewTop = screenTopFor height ts, viewLeft = 0}})

-- | The first line of a window of a height that ends with the screen.
screenTopFor :: Int -> TermState -> Int
screenTopFor height ts = max 0 (termScreenTop ts + fst (Vt.vtSize (tsVt ts)) - height)

-- | Typing mode is for terminals that run.
leaveIfNotTyping :: EditorM ()
leaveIfNotTyping = do
  ed <- get
  when (edMode ed == Terminal) $ case termOf (edDoc ed) of
    Just ts | Nothing <- tsExited ts -> pure ()
    _ -> setMode Normal

-- | After every event: terminals take the size of their windows (the
-- shell hears of it), typing mode keeps to running terminals, and its
-- cursor and view follow the shell's.
housekeep :: EditorM ()
housekeep = do
  ed <- get
  forM_ (allDocuments ed) $ \d -> forM_ (termOf d) $ \_ ->
    forM_ (shownSize (docId d) ed) $ \size ->
      update (docId d) $ \ts -> case termResize size ts of
        Just ts' -> (ts', [], True)
        Nothing -> (ts, [], False)
  leaveIfNotTyping
  follow

applyResult :: JobResult -> EditorM ()
applyResult = \case
  TermStarted i pid -> modify' (modifyDocument i (withTerm (termSetPid pid)))
  TermOutput i out -> update i (\ts -> let (ts', replies) = termFeed out ts in (ts', replies, True))
  TermExited i why -> do
    update i (\ts -> (termExited why ts, [], True))
    focused <- gets ((== i) . docId . edDoc)
    when focused (info ("the shell has ended (" <> why <> "; i starts it again)"))
    leaveIfNotTyping
  _ -> pure ()

-- | Change a terminal's state; the answers go to its shell, and (when
-- something changed) its buffer is brought up to date. Windows whose
-- cursor was on the terminal's cursor stay on it (and on the screen);
-- others keep their place in the output.
update :: Int -> (TermState -> (TermState, [ByteString], Bool)) -> EditorM ()
update i f = do
  ed <- get
  case find ((== i) . docId) (allDocuments ed) of
    Just d | Just ts <- termOf d -> do
      let (ts1, replies, changed) = f ts
      mapM_ (sendBytes i) replies
      when (Vt.vtSize (tsVt ts1) /= Vt.vtSize (tsVt ts)) $ request (TermResize i (Vt.vtSize (tsVt ts1)))
      when changed $ do
        let oldCursor = termCursor ts
            (ts2, buf, dropped) = termSync ts1 (docBuffer d)
            cursor = termCursor ts2
            shift (Pos l c) = Pos (max 0 (l - dropped)) c
            following sel = rangeHead (primary sel) == oldCursor
            selection sel
              | following sel = single (point cursor)
              | otherwise = clampSelection buf (mapRanges (\r -> r {rangeAnchor = shift (rangeAnchor r), rangeHead = shift (rangeHead r)}) sel)
            view height sel v
              | following sel = v {viewTop = screenTopFor height ts2, viewLeft = 0}
              | otherwise = v {viewTop = max 0 (viewTop v - dropped)}
            heightOf w = maybe (fst (Vt.vtSize (tsVt ts2))) (fst . textSize) (lookup w (windowBoxes ed))
            window w win
              | winDoc win == i = win {winSelection = selection (winSelection win), winView = view (heightOf w) (winSelection win) (winView win)}
              | otherwise = win
            focusedHere = docId (edDoc ed) == i
            focusedSel = docSelection d
        modify' $ \e ->
          (modifyDocument i (\doc -> doc {docBuffer = buf, docKind = TermDoc ts2, docVersion = docVersion doc + 1, docSelection = if focusedHere then selection focusedSel else selection (docSelection doc)}) e)
            { edWindows = IntMap.mapWithKey window (edWindows e)
            , edView = if focusedHere then view (heightOf (edFocus e)) focusedSel (edView e) else edView e
            }
    _ -> pure ()
