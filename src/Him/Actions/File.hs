-- | @:@ commands for files, buffers and quitting.
module Him.Actions.File
  ( exCommands
  , actions
  , openFile
  , closeCurrent
  , checkFiles
  , quitChecked
  ) where

import Control.Exception (IOException, try)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.State.Strict (gets, modify', put)
import Data.Text qualified as T
import Him.Action
import Him.Effect (Effect (..))
import Him.Buffer (lineCount)
import Him.Buffer qualified as Buffer
import Him.EditorM
import Him.Actions.Jump (jumping)
import Him.Document (DocKind (..), Document (..), changeDocument, clampSelection, displayName, isReadOnly, newDocument, unsaved)
import Him.Mode (Mode (..))
import Him.Options (OptionSpec (..), Options (..), defaultOptions, optionSpecs, setOption)
import Him.Json (Value (..))
import Him.Toml (parseToml, quoteString)
import Data.List (find, findIndex)
import Data.Maybe (fromMaybe)
import Control.Monad (when)
import Him.Editor
import Him.Ex (ExArgs (..), ExCommand (..))
import Him.Actions.Git (markGitReload)
import Him.Directory (listingDir, loadPath)
import Him.Lsp.Sync (closeEffects)
import Him.File (fileStamp, loadDocument, saveDocument)
import System.Directory (canonicalizePath, doesFileExist, getCurrentDirectory, setCurrentDirectory)

actions :: [Action]
actions =
  [ simple "buffer_next" GBuffers "Go to the next buffer" (jumping (modify' (switchBuffer 1)))
  , simple "buffer_previous" GBuffers "Go to the previous buffer" (jumping (modify' (switchBuffer (-1))))
  ]

exCommands :: [ExCommand]
exCommands =
  [ ExCommand ["write", "w"] "Write the file, optionally to a new path (refuses if the file changed on disk since it was read)" PathArgs $ \args ->
      () <$ write False args
  , ExCommand ["write!", "w!"] "Write the file, even over changes made on disk since it was read" PathArgs $ \args ->
      () <$ write True args
  , ExCommand ["quit", "q"] "Close the window; quit with the last one (refuses with unsaved changes in any buffer)" NoArgs $ \_ -> closeOrQuit quitChecked
  , ExCommand ["quit!", "q!"] "Close the window; quit with the last one, discarding unsaved changes" NoArgs $ \_ -> closeOrQuit quit
  , ExCommand ["quit-all", "qa"] "Quit (refuses with unsaved changes in any buffer)" NoArgs $ \_ -> quitChecked
  , ExCommand ["quit-all!", "qa!"] "Quit, discarding unsaved changes" NoArgs $ \_ -> quit
  , ExCommand ["write-quit", "wq", "x"] "Write the file and quit" PathArgs $ \args -> do
      ok <- write False args
      if ok then closeOrQuit quitChecked else pure ()
  , ExCommand ["write-quit!", "wq!", "x!"] "Write the file, even over changes made on disk, and quit" PathArgs $ \args -> do
      ok <- write True args
      if ok then closeOrQuit quitChecked else pure ()
  , ExCommand ["write-all", "wa"] "Write every modified buffer" NoArgs $ \_ -> () <$ writeAll
  , ExCommand ["write-quit-all", "wqa", "xa"] "Write every modified buffer and quit" NoArgs $ \_ -> do
      ok <- writeAll
      if ok then quit else pure ()
  , ExCommand ["open", "o", "edit", "e"] "Open files (switches to one already open)" PathArgs $ \case
      [] -> failWith ":open needs a path"
      paths -> jumping (mapM_ (openFile . T.unpack) paths)
  , ExCommand ["new", "n"] "Open a new scratch buffer" NoArgs $ \_ ->
      modify' (openBuffer (newDocument Nothing Buffer.empty))
  , ExCommand ["buffer-close", "bc", "bclose"] "Close the buffer (refuses with unsaved changes)" NoArgs $ \_ -> do
      dirty <- unsaved <$> getDoc
      if dirty
        then failWith "unsaved changes (use :bc! to discard them)"
        else closeCurrent
  , ExCommand ["buffer-close!", "bc!", "bclose!"] "Close the buffer, discarding unsaved changes" NoArgs $ \_ ->
      closeCurrent
  , ExCommand ["change-current-directory", "cd"] "Change the working directory (default: the listed one)" PathArgs $ \args -> do
      listed <- listingDir <$> getDoc
      case (args, listed) of
        ([dir], _) -> changeDirectory (T.unpack dir)
        ([], Just dir) -> changeDirectory dir
        ([], Nothing) -> failWith ":cd needs a directory"
        _ -> failWith ":cd takes one directory"
  , ExCommand ["action"] "Run an action by name, with arguments (e.g. :action goto_line 12)" NoArgs $ \args ->
      case parseInvocation (T.unwords args) of
        Left e -> failWith e
        Right inv -> request (RunAction inv)
  , ExCommand ["show-directory", "pwd"] "Show the working directory" NoArgs $ \_ ->
      liftIO getCurrentDirectory >>= info . T.pack
  , ExCommand ["reload", "rl"] "Load the file again from disk (refuses with unsaved changes)" NoArgs $ \_ -> reloadCurrent False
  , ExCommand ["reload!", "rl!"] "Load the file again from disk, discarding unsaved changes" NoArgs $ \_ -> reloadCurrent True
  , ExCommand ["reload-all", "rla"] "Load every unmodified buffer again from disk" NoArgs $ \_ -> reloadAll
  , ExCommand ["config-open"] "Open the config file (with the defaults if it does not exist yet)" NoArgs $ \_ -> request OpenConfig
  , ExCommand ["config-reload"] "Read the config file again and apply it" NoArgs $ \_ -> request ReloadConfig
  , ExCommand ["theme"] "Use a theme (Helix's, or one in themes/ next to the config file); without a name, show the current one" ThemeArgs $ \case
      [] -> request (ChangeTheme Nothing)
      [name] -> request (ChangeTheme (Just name))
      _ -> failWith "usage: :theme [name]"
  , ExCommand ["set-option", "set"] "Change a setting for this session (e.g. :set rulers [80, 120]); without a value, show it" SettingArgs $ \case
      [] -> failWith "usage: :set <setting> [value]"
      (key : rest) -> case (T.breakOn "=" key, rest) of
        ((k, v), []) | not (T.null v) -> setSetting k (T.drop 1 v)
        (_, []) -> showSetting key
        _ -> setSetting key (T.unwords rest)
  , ExCommand ["toggle-option", "toggle"] "Switch a setting to its next value for this session (e.g. :toggle cursorline)" SettingArgs $ \case
      [key] -> toggleSetting key
      _ -> failWith "usage: :toggle <setting>"
  , ExCommand ["buffer-next", "bn", "bnext"] "Go to the next buffer" NoArgs $ \_ -> modify' (switchBuffer 1)
  , ExCommand ["buffer-previous", "bp", "bprev"] "Go to the previous buffer" NoArgs $ \_ -> modify' (switchBuffer (-1))
  ]

-- | A setting by its key, with or without @editor.@ in front.
settingKey :: T.Text -> T.Text
settingKey key = fromMaybe key (T.stripPrefix "editor." key)

showSetting :: T.Text -> EditorM ()
showSetting key = case find ((== settingKey key) . osKey) optionSpecs of
  Nothing -> either failWith (const (pure ())) (setOption (settingKey key) JNull defaultOptions)
  Just spec -> gets edOptions >>= \o -> info (osKey spec <> " = " <> osShow spec o)

-- | Set a setting from its value as in the config file (@true@, @4@,
-- @[80, 120]@, @"relative"@); a bare word is a string.
setSetting :: T.Text -> T.Text -> EditorM ()
setSetting key raw = do
  o <- gets edOptions
  case setOption k (settingValue raw) o of
    Left e -> failWith e
    Right o' -> do
      modify' (\e -> e {edOptions = o'})
      showSetting k
      when (k == "escape-timeout") (info "escape-timeout is read at startup: it changes at the next start")
  where
    k = settingKey key

settingValue :: T.Text -> Value
settingValue raw = case parseToml ("v = " <> T.strip raw) of
  Right (JObject [("v", v)]) -> v
  _ -> JString (T.strip raw)

-- | A flag switches; a choice goes to its next value.
toggleSetting :: T.Text -> EditorM ()
toggleSetting key = case find ((== settingKey key) . osKey) optionSpecs of
  Nothing -> showSetting key
  Just spec
    | null (osValues spec) -> failWith (osKey spec <> " is not a flag or a choice; use :set " <> osKey spec <> " <value>")
    | otherwise -> do
        o <- gets edOptions
        let values = osValues spec
            current = findIndex (\v -> either (const False) ((== osShow spec o) . osShow spec) (osSet spec v o)) values
            next = values !! maybe 0 (\i -> (i + 1) `mod` length values) current
        setSetting (osKey spec) (renderValue next)
  where
    renderValue = \case
      JBool b -> if b then "true" else "false"
      JString t -> quoteString t
      v -> T.pack (show v)

-- | Read a document's file again: 'Left' with why not.
reloadDocument :: Bool -> Document -> EditorM (Either T.Text (Maybe Document))
reloadDocument force d = case (isReadOnly d, docPath d) of
  (True, _) -> case docKind d of
    DirectoryDoc _ -> Left . ("a directory listing is refreshed with " <>) <$> keyHint Directory "directory_refresh"
    _ -> pure (Left "this buffer has no file to reload")
  (_, Nothing) -> pure (Left "no file to reload")
  (_, Just path)
    | docDirty d && not force -> pure (Left "unsaved changes (use :reload! to discard them)")
    | otherwise -> do
        exists <- liftIO (doesFileExist path)
        if not exists
          then pure (Left (T.pack path <> " no longer exists"))
          else
            liftIO (loadDocument path) >>= \case
              Left e -> pure (Left e)
              Right fresh
                | docBuffer fresh == docBuffer d && not (docDirty d) -> pure (Right Nothing)
                | docBuffer fresh == docBuffer d -> pure (Right (Just d {docDirty = False, docSavedBuffer = docBuffer fresh, docFileStamp = docFileStamp fresh, docFileNoticed = Nothing}))
                | otherwise -> pure (Right (Just (reloaded fresh d)))

-- | The document with its file's new text: one undoable change; the
-- cursors stay where they were (clamped), and the git state is read again.
-- Its identity stays, so highlighting and the language server follow
-- through the version bump.
reloaded :: Document -> Document -> Document
reloaded fresh d =
  let buf = docBuffer fresh
   in markGitReload
        (changeDocument buf (clampSelection buf (docSelection d)) d)
          { docDirty = False
          , docSavedBuffer = buf
          , docLineEnding = docLineEnding fresh
          , docTrailingNewline = docTrailingNewline fresh
          , docFileStamp = docFileStamp fresh
          , docFileNoticed = Nothing
          }

reloadCurrent :: Bool -> EditorM ()
reloadCurrent force =
  getDoc >>= reloadDocument force >>= \case
    Left e -> failWith e
    Right Nothing -> info "already up to date"
    Right (Just d) -> do
      modifyDoc (const d)
      info ("reloaded " <> displayName d)

-- | Reload every buffer with a file and no unsaved changes.
reloadAll :: EditorM ()
reloadAll = do
  (bs, _) <- gets buffers
  results <- mapM (\b -> (docId (bufDoc b),) <$> reloadDocument False (bufDoc b)) [b | b <- bs, not (isReadOnly (bufDoc b)), docPath (bufDoc b) /= Nothing]
  mapM_ (\(i, r) -> either (const (pure ())) (mapM_ (\d -> modify' (modifyDocument i (const d)))) r) results
  let changed = length [() | (_, Right (Just _)) <- results]
      skipped = length [() | (_, Left _) <- results]
  info $
    "reloaded " <> T.pack (show changed) <> " buffer(s)"
      <> if skipped > 0 then ", skipped " <> T.pack (show skipped) <> " (unsaved changes or missing files)" else ""

-- | Notice files changed on disk by something else (a formatter, git):
-- a buffer without unsaved changes is loaded again (@auto-reload@); one
-- with them is left alone, and the change is reported once ('write' then
-- refuses to overwrite it without @!@). A file that was deleted is
-- reported too. Called every second or so by the frontend; 'True' when
-- something was noticed.
checkFiles :: EditorM Bool
checkFiles = do
  auto <- gets (optAutoReload . edOptions)
  docs <- gets (filter watched . allDocuments)
  changed <- liftIO (fmap concat (traverse (\d -> (\now -> [(d, now) | now /= docFileStamp d, Just now /= docFileNoticed d]) <$> fileStamp' d) docs))
  reports <- traverse (react auto) changed
  case concat reports of
    [] -> pure ()
    [one] -> info one
    many -> info (T.intercalate "; " many)
  pure (not (null changed))
  where
    watched d = docKind d == TextDoc && docPath d /= Nothing
    fileStamp' d = maybe (pure Nothing) fileStamp (docPath d)
    noticed d now = modify' (modifyDocument (docId d) (\x -> x {docFileNoticed = Just now}))
    react auto (d, now) = case now of
      Nothing -> [displayName d <> " was deleted on disk"] <$ noticed d now
      Just _
        | auto && not (docDirty d) ->
            reloadDocument False d >>= \case
              Right (Just fresh) -> do
                modify' (modifyDocument (docId d) (const fresh))
                pure ["reloaded " <> displayName d <> " (changed on disk)"]
              Right Nothing -> [] <$ modify' (modifyDocument (docId d) (\x -> x {docFileStamp = now}))
              Left e -> [e] <$ noticed d now
        | otherwise -> [displayName d <> " changed on disk (:reload! loads it, :w! keeps yours)"] <$ noticed d now

-- | Close the current buffer, telling its language server.
closeCurrent :: EditorM ()
closeCurrent = do
  getDoc >>= mapM_ request . closeEffects
  modify' closeBuffer

-- | Quit unless a buffer has unsaved changes.
-- | Close the focused window, or with only one left do the given quit
-- (Helix's @:q@).
closeOrQuit :: EditorM () -> EditorM ()
closeOrQuit quitting = gets closeWindow >>= maybe quitting put

quitChecked :: EditorM ()
quitChecked = do
  dirty <- gets (filter unsaved . map bufDoc . fst . buffers)
  case dirty of
    [] -> quit
    [d] -> failWith ("unsaved changes in " <> displayName d <> " (use :q! to discard them, or :wq to save)")
    ds -> failWith (T.pack (show (length ds)) <> " buffers have unsaved changes (use :q! to discard them, or :wa to save)")

changeDirectory :: FilePath -> EditorM ()
changeDirectory dir =
  liftIO (try (setCurrentDirectory dir >> getCurrentDirectory)) >>= \case
    Left e -> failWith ("could not change directory: " <> T.pack (show (e :: IOException)))
    Right now -> info ("working directory: " <> T.pack now)

-- | Show a file or directory: switch to its buffer if it is open, otherwise
-- load it (a missing file opens as an empty buffer that :w creates; a
-- directory opens as a listing).
openFile :: FilePath -> EditorM ()
openFile path = do
  want <- liftIO (canonical path)
  (bs, _) <- gets buffers
  open <- liftIO (traverse (traverse canonical . docPath . bufDoc) bs)
  case lookup (Just want) (zip open [0 ..]) of
    Just i -> modify' (gotoBuffer i)
    Nothing -> do
      showHidden <- gets (optShowHidden . edOptions)
      liftIO (loadPath showHidden path) >>= \case
        Left e -> failWith ("could not open " <> T.pack path <> ": " <> e)
        Right doc -> modify' (openBuffer doc)
  where
    canonical p = either (const p) id <$> (try (canonicalizePath p) :: IO (Either IOException FilePath))

-- | Write every modified buffer that has a path. False if any could not be
-- written.
writeAll :: EditorM Bool
writeAll = do
  (bs, cur) <- gets buffers
  results <- traverse (\(i, b) -> saveBuffer i (bufDoc b)) (zip [0 ..] bs)
  modify' (gotoBuffer cur)
  let failed = length (filter (== Just False) results)
      written = length (filter (== Just True) results)
  if failed == 0
    then True <$ info ("wrote " <> T.pack (show written) <> " buffer(s)")
    else False <$ failWith (T.pack (show failed) <> " buffer(s) could not be written")
  where
    saveBuffer i doc
      | not (unsaved doc) = pure Nothing
      | otherwise = do
          modify' (gotoBuffer i)
          Just <$> write False []

-- | Save to the given path (and remember it), or to the document's path.
-- Unless forced, a file changed on disk since it was read or written
-- here is not overwritten.
write :: Bool -> [T.Text] -> EditorM Bool
write force args = do
  doc <- getDoc
  case (args, docPath doc) of
    _ | isReadOnly doc -> False <$ failWith (case docKind doc of
                            ImageDoc _ -> "an image cannot be written"
                            _ -> "a directory listing cannot be written")
    ([path], _) -> saveTo (T.unpack path)
    ([], Just path) -> saveTo path
    ([], Nothing) -> False <$ failWith "no file name (use :w <path>)"
    _ -> False <$ failWith ":write takes at most one path"
  where
    saveTo path = do
      doc <- getDoc
      now <- liftIO (fileStamp path)
      if not force && docPath doc == Just path && now /= Nothing && now /= docFileStamp doc
        then False <$ failWith (T.pack path <> " changed on disk since it was read (:reload! loads it, :w! overwrites it)")
        else saveNow path doc
    saveNow path doc =
      liftIO (saveDocument path doc) >>= \case
        Left e -> False <$ failWith ("could not write " <> T.pack path <> ": " <> e)
        Right bytes -> do
          stamp <- liftIO (fileStamp path)
          modifyDoc (\d -> markGitReload d {docPath = Just path, docDirty = False, docSavedBuffer = docBuffer doc, docSaves = docSaves d + 1, docFileStamp = stamp, docFileNoticed = Nothing})
          info $
            "\"" <> T.pack path <> "\" written, "
              <> T.pack (show (lineCount (docBuffer doc)))
              <> "L, "
              <> T.pack (show bytes)
              <> "B"
          pure True
