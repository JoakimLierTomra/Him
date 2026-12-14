-- | The @:@ command line: entering it, editing it, and running it. The
-- same keys edit the search prompts and a picker's query ("Him.LineEdit").
module Him.Actions.CommandLine
  ( actions
  , cmdlineInsert
  , liveCompletions
  , commandMenuPlugin
  , commandMenuName
  ) where

import Control.Exception (IOException, try)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.State.Strict (get, gets, modify')
import Control.Monad (when)
import Data.List (find, isPrefixOf, sort)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import System.Directory (doesDirectoryExist, listDirectory)
import Him.Action
import Him.EditorM
import Him.Config (Plugin, plugin)
import Him.Info (commandMenuName)
import Him.Actions.Directory (runFileAction)
import Him.Actions.Lsp qualified as Lsp
import Him.Actions.Picker (editQuery)
import Him.Effect (Effect (SaveHistory))
import Him.LineEdit (LineEdit (..), applyLineEdit, insertChar)
import Him.PromptHistory (HistoryKind (..), addEntry, recall)
import Him.Actions.Search (cancelSearch, executeSearch, executeSelect)
import Him.Editor (CmdCompletions (..), Editor (..), PromptKind (..), startPrompt)
import Him.Ex (ExArgs (..), ExCommand (..), runExLine)
import Him.Theme.Load (themeNames)
import Him.Mode (Mode (..))
import Him.Json (Value (..))
import Him.Options (OptionSpec (..), optionSpecs)

-- | The list of choices under the @:@ line (ADR prompt-input). The core
-- shows it while this is on; without it, @tab@ still completes and cycles
-- on the line, with nothing listed.
commandMenuPlugin :: Plugin
commandMenuPlugin = plugin commandMenuName "The list of commands and candidates under the : line"

actions :: [ExCommand] -> [Action]
actions exTable =
  [ simple "command_mode" GPrompt "Enter a : command (from select mode it runs there, e.g. :format formats the selection)" (openExPrompt "")
  , action "command_mode_with" GPrompt "Enter a : command that starts with this text (command_mode_with \"magit-commit \")" (text "text") openExPrompt
  , simple "cmdline_cancel" GPrompt "Leave the command line" cancel
  , simple "cmdline_backspace" GPrompt "Delete the character before the cursor (leave if the line is empty)" $
      gets edCmdLine >>= \case
        t | T.null t -> cancel
        _ -> editLine (applyLineEdit DeleteBackward)
  , simple "cmdline_execute" GPrompt "Run the typed command" $ do
      line <- gets edCmdLine
      prompt <- gets edPrompt
      mapM_ (remember line) (historyKind prompt)
      setLine ("", 0)
      setMode (promptMode prompt)
      case prompt of
        ExPrompt _ -> runExLine exTable line
        SearchPrompt dir origin -> executeSearch dir origin line
        SelectPrompt kind origin -> executeSelect kind origin line
        FilePrompt act -> runFileAction act line
        RenamePrompt at -> Lsp.renameTo at line
  , simple "cmdline_complete" GPrompt "Complete the command name or argument; again: the next candidate" (complete exTable 1)
  , simple "cmdline_complete_previous" GPrompt "Complete; again: the previous candidate" (complete exTable (-1))
  , simple "cmdline_history_previous" GPrompt "The previous : command or search that starts with what is typed" (recallHistory 1)
  , simple "cmdline_history_next" GPrompt "The next : command or search that starts with what is typed (back to what was typed)" (recallHistory (-1))
  ]
    <> map lineEditAction lineEdits
    <> [ action "ex" GPrompt "Run a : command, e.g. ex \"w\"" (text "command") (runExLine exTable)
       ]

cancel :: EditorM ()
cancel = do
  prompt <- gets edPrompt
  setLine ("", 0)
  setMode (promptMode prompt)
  case prompt of
    SearchPrompt _ origin -> cancelSearch origin
    SelectPrompt _ origin -> cancelSearch origin
    FilePrompt _ -> pure ()
    RenamePrompt _ -> pure ()
    ExPrompt _ -> pure ()

-- | Open the @:@ line with some text. A command typed in select mode runs
-- in select mode (and comes back to it), as in Helix.
openExPrompt :: T.Text -> EditorM ()
openExPrompt t = do
  from <- gets edMode
  modify' (startPrompt (ExPrompt (if from == Select then Select else Normal)) t)
  setMode CmdLine

-- | The mode to go back to when the prompt is done.
promptMode :: PromptKind -> Mode
promptMode = \case
  ExPrompt from -> from
  _ -> Normal

-- | Which history a prompt keeps what was typed in.
historyKind :: PromptKind -> Maybe HistoryKind
historyKind = \case
  ExPrompt _ -> Just CommandHistory
  SearchPrompt {} -> Just SearchHistory
  SelectPrompt {} -> Just SearchHistory
  FilePrompt _ -> Nothing
  RenamePrompt _ -> Nothing

remember :: T.Text -> HistoryKind -> EditorM ()
remember line kind = do
  entries <- gets (addEntry line . fromMaybe [] . Map.lookup kind . edHistories)
  modify' (\e -> e {edHistories = Map.insert kind entries (edHistories e)})
  request (SaveHistory kind entries)

-- | @up@ / @down@: step through the entries that start with the text typed
-- before the walk began (Vim's prompt history).
recallHistory :: Int -> EditorM ()
recallHistory step = do
  ed <- get
  case historyKind (edPrompt ed) of
    Nothing -> pure ()
    Just kind ->
      case recall step (edCmdLine ed) (edRecall ed) (fromMaybe [] (Map.lookup kind (edHistories ed))) of
        Nothing -> pure ()
        Just (t, walk) -> do
          setLine (t, T.length t)
          modify' (\e -> e {edRecall = walk})

cmdlineInsert :: Char -> EditorM ()
cmdlineInsert c = editLine (insertChar c)

-- | Edit the line at its cursor.
editLine :: ((T.Text, Int) -> (T.Text, Int)) -> EditorM ()
editLine f = gets (\e -> f (edCmdLine e, edCmdCursor e)) >>= setLine

-- | Set the line and cursor. A changed line ends a history walk, drops
-- the completions (they are listed again for it, 'liveCompletions'), and
-- schedules a search's incremental preview.
setLine :: (T.Text, Int) -> EditorM ()
setLine (t, c) = modify' $ \e ->
  let changed = t /= edCmdLine e
   in if not changed
        then e {edCmdCursor = c}
        else
          e
            { edCmdLine = t
            , edCmdCursor = c
            , edCompletions = Nothing
            , edRecall = Nothing
            , edPreviewPending = case edPrompt e of
                SearchPrompt {} -> True
                SelectPrompt {} -> True
                FilePrompt {} -> False
                RenamePrompt {} -> False
                ExPrompt _ -> False
            }

-- | The keys that move and delete on a one-line input, in whichever is
-- open: the command line or a picker's query.
lineEdits :: [(T.Text, LineEdit, T.Text)]
lineEdits =
  [ ("input_char_left", CharLeft, "Move the cursor left")
  , ("input_char_right", CharRight, "Move the cursor right")
  , ("input_word_left", WordLeft, "Move the cursor to the previous word's start")
  , ("input_word_right", WordRight, "Move the cursor past the next word")
  , ("input_line_start", LineStart, "Move the cursor to the start")
  , ("input_line_end", LineEnd, "Move the cursor to the end")
  , ("input_delete_char_forward", DeleteForward, "Delete the character under the cursor")
  , ("input_delete_word_backward", DeleteWordBackward, "Delete the word before the cursor")
  , ("input_delete_to_end", DeleteToEnd, "Delete from the cursor to the end")
  , ("input_delete_to_start", DeleteToStart, "Delete from the start to the cursor")
  ]

lineEditAction :: (T.Text, LineEdit, T.Text) -> Action
lineEditAction (name, e, doc) =
  simple name GPrompt (doc <> " (on the command line or a picker's query)") $
    gets edMode >>= \case
      CmdLine -> editLine (applyLineEdit e)
      Picking -> editQuery (applyLineEdit e)
      _ -> pure ()

-- | List the candidates for the word at the end of the @:@ line, as it is
-- typed (after every key, "Him.Session"). Not while the cursor is inside
-- the line, while @tab@ cycles, or while walking the history.
liveCompletions :: [ExCommand] -> EditorM ()
liveCompletions exTable = do
  ed <- get
  let atEnd = edCmdCursor ed >= T.length (edCmdLine ed)
  when (edMode ed == CmdLine && atEnd && edCompletions ed == Nothing && edRecall ed == Nothing) $
    case edPrompt ed of
      ExPrompt _ -> do
        cc <- candidatesFor exTable (edCmdLine ed)
        modify' (\e -> e {edCompletions = Just cc})
      _ -> pure ()

-- | The candidates for the word at the end of a @:@ line: a command name,
-- or the last argument when the command takes paths or names.
candidatesFor :: [ExCommand] -> T.Text -> EditorM CmdCompletions
candidatesFor exTable line = do
  let (name, rest) = T.break (== ' ') line
      (before, arg) = T.breakOnEnd " " line
      command = find ((name `elem`) . exNames) exTable
      starting = filter (arg `T.isPrefixOf`)
      plain cs = [(c, (shortName c, "")) | c <- cs]
  (from, candidates) <-
    if T.null rest
      then -- One row per command, put on the line by the first of its names
      -- the typed text starts.
        pure ("", [(n <> " ", (T.intercalate ", " (exNames c), exDoc c)) | c <- exTable, n : _ <- [filter (name `T.isPrefixOf`) (exNames c)]])
      else case exArgs <$> command of
        Just PathArgs -> (before,) . plain <$> liftIO (completePath (T.unpack arg))
        Just (NameArgs names) -> pure (before, plain (starting names))
        Just ThemeArgs -> (before,) . plain . starting <$> liftIO themeNames
        Just SettingArgs -> pure (before, [(c, (c, doc)) | (c, doc) <- settingCandidates (T.words rest) arg, arg `T.isPrefixOf` c])
        _ -> pure (before, [])
  pure (CmdCompletions from (map fst candidates) (map snd candidates) Nothing)
  where
    -- A path's last component.
    shortName t =
      let dir = "/" `T.isSuffixOf` t
          base = T.takeWhileEnd (/= '/') (T.dropWhileEnd (== '/') t)
       in base <> if dir then "/" else ""

-- | A setting's key (with its description), then its values when it has
-- few (a flag's, a choice's).
settingCandidates :: [T.Text] -> T.Text -> [(T.Text, T.Text)]
settingCandidates typed arg = case (typed, T.null arg) of
  ([], _) -> keys
  ([_], False) -> keys
  ([key], True) -> values key
  ([key, _], False) -> values key
  _ -> []
  where
    keys = [(osKey s, osDoc s) | s <- optionSpecs]
    values key =
      [ (case v of JBool b -> if b then "true" else "false"; JString t -> t; _ -> "", "")
      | spec <- optionSpecs
      , osKey spec == fromMaybe key (T.stripPrefix "editor." key)
      , v <- osValues spec
      ]

-- | @tab@ on the @:@ line. With one candidate, the word becomes it. With
-- several, the line is extended to their common prefix; when that adds
-- nothing, or the line already steps through them, it steps to the next
-- candidate (the previous one with @step = -1@), as in Helix.
complete :: [ExCommand] -> Int -> EditorM ()
complete exTable step = do
  ed <- get
  case edPrompt ed of
    ExPrompt _ -> do
      let line = edCmdLine ed
      cc <- maybe (candidatesFor exTable line) pure (edCompletions ed)
      case ccCandidates cc of
        [] -> pure ()
        [c] | ccSelected cc == Nothing -> setLine (end (ccBefore cc <> c))
        cs
          | ccSelected cc == Nothing
          , extended <- ccBefore cc <> commonPrefix cs
          , extended /= line ->
              setLine (end extended)
          | otherwise -> cycleTo cc
    _ -> pure ()
  where
    end t = (t, T.length t)
    cycleTo cc = do
      let n = length (ccCandidates cc)
          i = case ccSelected cc of
            Nothing -> if step > 0 then 0 else n - 1
            Just j -> (j + step) `mod` n
      setLine (end (ccBefore cc <> (ccCandidates cc !! i)))
      modify' (\e -> e {edCompletions = Just cc {ccSelected = Just i}})

commonPrefix :: [T.Text] -> T.Text
commonPrefix [] = ""
commonPrefix (c : cs) = foldl' (\p x -> maybe "" (\(q, _, _) -> q) (T.commonPrefixes p x)) c cs

-- | Paths starting with the typed text; directories end in @/@.
completePath :: FilePath -> IO [T.Text]
completePath typed = do
  let (dir, base) = splitPath typed
      listDir = if null dir then "." else dir
  entries <- either (const []) id <$> (try (listDirectory listDir) :: IO (Either IOException [FilePath]))
  let hidden e = "." `isPrefixOf` e && not ("." `isPrefixOf` base)
      matches = sort [e | e <- entries, base `isPrefixOf` e, not (hidden e)]
  traverse (\e -> do
    isDir <- doesDirectoryExist (dir <> e)
    pure (T.pack (dir <> e <> if isDir then "/" else ""))) matches
  where
    splitPath p = let (b, d) = break (== '/') (reverse p) in (reverse d, reverse b)
