-- | The editor session without a frontend: turning events into state
-- changes (keys through the keymap, job results), the effects that need
-- the config, housekeeping after each event, and plugins coming and going.
-- The main loop ("Him.App") drives it, whichever front end it runs on.
module Him.Session
  ( loadConfig
  , loadConfigWith
  , openAll
  , handleEvent
  , housekeeping
  , withPlugins
  , switchPlugins
  ) where

import Him.KeyHints (HintScope (..), keyFor)
import Control.Monad (forM_, unless, when)
import Control.Monad.Trans.State.Strict (get, gets, modify')
import Data.Map.Strict qualified as Map
import Data.Char (digitToInt, isDigit)
import Data.List (isPrefixOf, partition)
import Data.Maybe (fromMaybe, isJust, isNothing)
import Data.Set qualified as Set
import Data.IntSet qualified as IntSet
import Him.PluginEvent (detectEvents)
import Him.PluginEvent qualified as PE
import Him.PluginUI (Canvas (..), OpenCanvas (..), dropDocuments, keymapOf)
import Him.Selection (primary, rangeHead)
import Data.Text qualified as T
import Him.Buffer qualified as Buffer
import Him.Action (Bound (..), bindInvocation)
import Him.Effect (Effect (..), JobResult (..))
import Him.EditorM (failWith, request)
import Him.EditorM qualified as Command
import Him.Config (Config (..), Plugin (..), pluginOn)
import Him.Config.Default (configWithPlugins, defaultPluginsOf, plugins)
import Him.Document (DocKind (..), Document (..), newDocument)
import Him.Actions.Term qualified as Term
import Him.History qualified as History
import Him.Actions.File qualified as File
import Him.Actions.Register qualified as Register
import Him.Actions.Motion qualified as Motion
import Him.Actions.Picker qualified as Picker
import Him.Actions.CommandLine (cmdlineInsert, liveCompletions)
import Him.Edit (insertAtHead, pasteBefore)
import Him.Actions.Jump qualified as Jump
import Him.Actions.Syntax qualified as Syntax
import Him.Info (commandMenuName, refreshInfo)
import Him.UserConfig (UserConfig (..), applyUserConfigIn, configPath, defaultConfigTextFor, emptyUserConfig, loadUserConfigWith)
import Control.Monad.IO.Class (liftIO)
import System.Directory (doesFileExist)
import Him.Palette (paletteItems)
import Him.Picker (PickTarget (..), Picker (..), newPicker, pickerItem)
import Him.Mode (Mode (..))
import Him.Editor
import Him.Event (Event (..))
import Him.Key (Key (..), KeyCode (..), plain, showKey)
import Him.Keymap (Keymap, Resolved (..), emptyKeymap, resolve, unionKeymap)
import Him.Log (logMsg)
import Him.Viewport (ensureCursorVisible)
import System.Exit (die)

-- | The config: the user's file on top of the defaults. On a problem, the
-- defaults and a message naming the first one (all are logged).
loadConfig :: IO (UserConfig, Config, Maybe T.Text)
loadConfig = loadConfigWith plugins

-- | The same, for a build with these plugins ("Him.Main").
loadConfigWith :: [Plugin] -> IO (UserConfig, Config, Maybe T.Text)
loadConfigWith every = do
  path <- configPath
  defaults <- either (die . T.unpack) pure (configWithPlugins every (defaultPluginsOf every) Map.empty)
  loadUserConfigWith every path >>= \case
    Left errs -> broken path defaults errs
    Right uc -> case applyUserConfigIn every uc of
      Left e -> broken path defaults (T.lines e)
      Right config -> pure (uc, config, Nothing)
  where
    broken path defaults errs = do
      logMsg ("config " <> path <> ": " <> T.unpack (T.unlines errs))
      let first = case errs of
            e : _ -> e
            [] -> "?"
          more = if length errs > 1 then " (and " <> T.pack (show (length errs - 1)) <> " more)" else ""
      pure (emptyUserConfig, defaults, Just ("config: " <> first <> more <> "; using the defaults (:config-open)"))

-- | An editor showing the first document, with the others open behind it.
openAll :: (Int, Int) -> [Document] -> Editor
openAll size docs = case docs of
  [] -> newEditor size (newDocument Nothing Buffer.empty)
  d : ds -> gotoBuffer 0 (foldl (flip openBuffer) (newEditor size d) ds)

handleEvent :: Config -> Event -> Command.EditorM ()
handleEvent config event = do
  -- Texts that name keys follow the config in use (a reload, a plugin
  -- switched, a test's own config).
  modify' (\e -> e {edKeyHints = cfgKeyHints config})
  handle config event

handle :: Config -> Event -> Command.EditorM ()
handle config (EvResize rows cols) = do
  modify' (\e -> e {edSize = (rows, cols)})
  -- More lines may be visible now; they need highlighting.
  housekeeping config
handle config EvClose = do
  File.quitChecked
  housekeeping config
handle config (EvJob result) = do
  Picker.applyJobResult result
  Syntax.applySyntaxResult result
  mapM_ (`plJobResult` result) (cfgPlugins config)
  -- A plugin process's output goes to the plugin that started it.
  case result of
    ProcessLine key line -> toOwner key (`PE.ProcessOutput` line)
    ProcessDone key code -> toOwner key (`PE.ProcessExited` code)
    TimerTick key -> toOwner key PE.TimerFired
    _ -> pure ()
  runEffects config
  housekeeping config
  where
    toOwner key event =
      let (owner, name) = T.breakOn ":" key
       in mapM_ (\p -> plEvent p (event (T.drop 1 name))) [p | p <- cfgPlugins config, plName p == owner]
handle config EvTick =
  File.checkFiles >>= \changed -> when changed (runEffects config >> housekeeping config)
handle config (EvPaste text) = do
  paste text
  afterKey config
handle config (EvKey key) =
  gets edCanvas >>= \case
    -- An open canvas has every key (ADR plugin-canvas).
    Just oc -> canvasKey config oc key >> afterKey config
    Nothing -> logged key $ do
      -- A key some command waits for (the character after f) is that
      -- command's, not the keymap's.
      awaited <- Motion.awaitedKey key
      if awaited then afterKey config else keyThroughKeymap config key

-- | Pasted text (bracketed paste) goes in as it is: in insert mode at each
-- cursor, without auto-pairs or auto-indent; on the @:@ line and in a
-- picker's query as one line; in normal and select mode before each
-- selection, which it becomes, as Helix does. A canvas ignores it.
paste :: T.Text -> Command.EditorM ()
paste text = do
  ed <- get
  let oneLine = T.map (\c -> if c == '\n' || c == '\t' then ' ' else c) (T.dropWhileEnd (== '\n') text)
  case edMode ed of
    _ | isJust (edCanvas ed) || T.null text -> pure ()
    _ | TermDoc _ <- docKind (edDoc ed) -> Term.termPaste text
    Insert -> do
      modify' (\e -> e {edCompletion = Nothing})
      Command.edit (insertAtHead text)
    CmdLine -> mapM_ cmdlineInsert (T.unpack oneLine)
    Picking -> mapM_ Picker.pickerInsert (T.unpack oneLine)
    Normal -> Command.edit (pasteBefore text)
    Select -> Command.edit (pasteBefore text)
    _ -> pure ()

-- | Note a typed key for @.@ and for a macro being recorded (keys being
-- replayed are not noted again). When the command is complete (and any
-- insert mode it entered is left) and it changed the text, its keys are
-- what @.@ repeats.
logged :: Key -> Command.EditorM () -> Command.EditorM ()
logged key run =
  gets edReplaying >>= \case
    0 -> do
      modify' $ \e ->
        let cl = edCommandLog e
         in e
              { edRecording = fmap (fmap (key :)) (edRecording e)
              , edCommandLog = if null (clKeys cl) then CommandLog [key] (docStamp e) False else cl {clKeys = key : clKeys cl}
              }
      run
      modify' finishCommand
    _ -> run
  where
    docStamp e = (docId (edDoc e), docVersion (edDoc e))
    finishCommand e
      | not complete = e
      | otherwise =
          e
            { edCommandLog = CommandLog [] (0, 0) False
            , edLastChange = if changed && not (clNotRepeatable cl) then reverse (clKeys cl) else edLastChange e
            }
      where
        cl = edCommandLog e
        (startDoc, startVersion) = clStart cl
        changed = docId (edDoc e) == startDoc && docVersion (edDoc e) /= startVersion
        complete =
          null (edPending e)
            && isNothing (edAwait e)
            && isNothing (edCount e)
            && isNothing (edSelectedRegister e)
            && edMode e `elem` [Normal, Select, Directory, Terminal]

-- | A key while a plugin's canvas is open: its keymap's bindings run;
-- other keys go to the plugin as 'PE.CanvasKey', except an unbound @esc@,
-- which closes the canvas ('PE.CanvasClosed').
canvasKey :: Config -> OpenCanvas -> Key -> Command.EditorM ()
canvasKey config oc key = do
  pending <- gets edPending
  let keys = pending <> [key]
      keymap = fromMaybe emptyKeymap (canvasKeymap (ocCanvas oc) >>= (`Map.lookup` cfgKeymapLayers config))
      setPending ks = modify' (\e -> e {edPending = ks})
      toOwner ev = sequence_ [plEvent p ev | p <- cfgPlugins config, plName p == ocOwner oc]
  case resolve keymap keys of
    NeedMore -> setPending keys
    Found bound -> setPending [] >> boundRun bound
    NoMatch
      | null pending && key == plain KEsc -> do
          modify' (\e -> e {edCanvas = Nothing})
          toOwner (PE.CanvasClosed (ocName oc))
      | otherwise -> do
          setPending []
          mapM_ (toOwner . PE.CanvasKey (ocName oc) . showKey) keys

keyThroughKeymap :: Config -> Key -> Command.EditorM ()
keyThroughKeymap config key = do
  -- A popup (hover) lasts until the next key; signature help stays while
  -- typing in insert mode (it closes at ')' or when insert mode ends).
  modify' $ \e ->
    let keep = edMode e == Insert && fmap infoTitle (edPopup e) == Just "signature"
     in e {edPopup = if keep then edPopup e else Nothing}
  ed <- get
  let pending = edPending ed
      keys = pending <> [key]
      modeKeymap = Map.findWithDefault emptyKeymap (keymapMode ed) (cfgKeymaps config)
      -- A plugin's keymap for the buffer goes over normal mode's (ADR plugin-canvas).
      keymap = case keymapOf (docId (edDoc ed)) (edPluginUI ed) >>= (`Map.lookup` cfgKeymapLayers config) of
        Just layer | keymapMode ed `elem` [Normal, Select] -> unionKeymap layer modeKeymap
        _ -> modeKeymap
      setPending ks = modify' (\e -> e {edPending = ks})
      clearCount = modify' (\e -> e {edCount = Nothing})
  when (null pending) $ modify' (\e -> e {edStatus = Nothing, edSticky = Nothing})
  let sticky = case edSticky ed of
        Just p | not (null pending), p `isPrefixOf` pending -> Just p
        _ -> Nothing
      -- After a command, a sticky prefix is pending again, unless the
      -- command left the mode or waits for a key.
      restick = forM_ sticky $ \p -> do
        e <- get
        when (edMode e == edMode ed && isNothing (edAwait e) && null (edPending e)) $
          modify' (\e' -> e' {edPending = p, edSticky = Just p})
  replay <- case countDigit ed keymap key of
    Just n -> False <$ modify' (\e -> e {edCount = Just n})
    Nothing -> case resolve keymap keys of
      NeedMore -> False <$ setPending keys
      Found bound -> do
        setPending []
        clearCount
        case (edCount ed, boundCounted bound) of
          (Just n, Just counted) -> counted n
          _ -> boundRun bound
        -- A register chosen with " is for this one command.
        when (isJust (edSelectedRegister ed)) $ modify' (\e -> e {edSelectedRegister = Nothing})
        restick
        pure False
      NoMatch
        -- A started sequence that does not go on, of keys that mean
        -- something on their own (the first j of a "j j" bound in insert
        -- mode): they act as typed, and this key starts afresh.
        | not (null pending)
        , Just typed <- traverse (cfgFallback config (edMode ed)) pending -> do
            setPending []
            sequence_ typed
            pure True
        | otherwise -> do
            setPending []
            modify' (\e -> e {edSticky = Nothing})
            clearCount
            modify' (\e -> e {edSelectedRegister = Nothing})
            -- Only a key typed on its own falls back (a failed chord is dropped).
            when (null pending) $ sequence_ (cfgFallback config (edMode ed) key)
            pure False
  if replay then keyThroughKeymap config key else afterKey config

-- | What follows every key: effects, undo grouping, background state, the
-- info box.
afterKey :: Config -> Command.EditorM ()
afterKey config = do
  runEffects config
  commitOutsideInsert
  housekeeping config
  when (pluginOn commandMenuName config) $ liveCompletions (cfgExCommands config)
  modify' (refreshInfo config)

-- | Keep the current document's background state current (highlighting,
-- and whatever the plugins track): it asks for jobs when something
-- changed.
housekeeping :: Config -> Command.EditorM ()
housekeeping config = do
  -- The view moves with the cursor before rendering; follow it here too,
  -- so highlighting asks for the lines that will be shown.
  modify' ensureCursorVisible
  Syntax.syntaxHousekeeping
  mapM_ plHousekeeping (cfgPlugins config)
  Picker.pickerHousekeeping
  modify' Jump.syncJumps
  pluginEvents config

-- | Tell the plugins what happened since the last event (ADR plugin-building-blocks), and
-- forget what they showed for documents that closed. Effects their
-- handlers ask for run at once; events those cause wait for the next
-- round.
pluginEvents :: Config -> Command.EditorM ()
pluginEvents config = do
  ed <- get
  let docs = allDocuments ed
      (events, seen) = detectEvents docs (docId (edDoc ed)) (rangeHead (primary (docSelection (edDoc ed)))) (edMode ed) (edSeen ed)
  modify' (\e -> e {edSeen = seen})
  if null events
    then pure ()
    else do
      when (any isClosed events) $
        modify' (\e -> e {edPluginUI = dropDocuments (IntSet.fromList (map docId docs)) (edPluginUI e)})
      sequence_ [plEvent p ev | ev <- events, p <- cfgPlugins config]
      runEffects config
  where
    isClosed = \case
      PE.BufferClosed _ -> True
      _ -> False

-- | What the editor needs to know about the enabled plugins.
withPlugins :: Config -> Editor -> Editor
withPlugins config ed = ed {edSignLane = any plSigns (cfgPlugins config), edKeyHints = cfgKeyHints config}

-- | Going from one config's plugins to another's: the ones switched off
-- clear up, the ones switched on start, and the gutter follows.
switchPlugins :: Config -> Config -> Command.EditorM ()
switchPlugins old new = do
  let names = Set.fromList . map plName . cfgPlugins
      gone = [p | p <- cfgPlugins old, plName p `Set.notMember` names new]
      added = [p | p <- cfgPlugins new, plName p `Set.notMember` names old]
  mapM_ plDisable gone
  -- What a plugin showed and the processes it ran go with it.
  forM_ gone $ \p -> do
    modify' (\e -> e {edPluginUI = Map.delete (plName p) (edPluginUI e)})
    request (ProcessStopAll (plName p))
    request (TimerStopAll (plName p))
    -- Its canvas too.
    modify' (\e -> e {edCanvas = if fmap ocOwner (edCanvas e) == Just (plName p) then Nothing else edCanvas e})
  mapM_ plEnable added
  -- A plugin switched on hears about what is open already, as it would
  -- have at startup (ADR plugin-api).
  ed <- get
  let greeting = map (PE.BufferOpened . docId) (allDocuments ed) <> [PE.BufferEntered (docId (edDoc ed))]
  sequence_ [plEvent p ev | p <- added, ev <- greeting]
  modify' (withPlugins new)
  housekeeping new

-- | Carry out the effects the key's action requested that need the config
-- (ADR effects-and-runtime). An action run this way may request more; a chain is cut off
-- after a few rounds so a loop cannot hang the editor.
runEffects :: Config -> Command.EditorM ()
runEffects config = go (8 :: Int)
  where
    go 0 = modify' (\e -> e {edEffects = filter (not . immediate) (edEffects e)})
    go n = do
      (now, later) <- gets (partition immediate . edEffects)
      if null now
        then pure ()
        else do
          modify' (\e -> e {edEffects = later})
          mapM_ perform now
          go (n - 1)
    -- Jobs are left for the main loop, which owns the runtime.
    immediate = \case
      RunAction _ -> True
      ReplayKeys _ -> True
      OpenPalette -> True
      OpenConfig -> True
      PluginCommand Nothing -> True
      ClipboardSet {} -> True
      ClipboardGet {} -> True
      _ -> False
    perform = \case
      StartJob _ -> pure ()
      CancelJob _ -> pure ()
      LspSend _ _ -> pure ()
      LspStop _ -> pure ()
      Suspend -> pure ()
      ResetFontSize -> pure ()
      ReloadConfig -> pure ()
      ChangeTheme _ -> pure ()
      LspStopAll -> pure ()
      ReplStart {} -> pure ()
      ReplSend {} -> pure ()
      ReplInterrupt _ -> pure ()
      ReplStop _ -> pure ()
      TermStart {} -> pure ()
      TermSend _ _ -> pure ()
      TermResize _ _ -> pure ()
      TermStop _ -> pure ()
      ChatSend {} -> pure ()
      ChatCancel _ -> pure ()
      ProcessStart {} -> pure ()
      ProcessSend _ _ -> pure ()
      ProcessStop _ -> pure ()
      ProcessStopAll _ -> pure ()
      TimerStart _ _ -> pure ()
      TimerStop _ -> pure ()
      TimerStopAll _ -> pure ()
      SaveHistory _ _ -> pure ()
      ChatAnswer {} -> pure ()
      PluginCommand (Just _) -> pure ()
      ClipboardSet c vs -> Register.clipboardSet (cfgClipboardProviders config) c vs
      ClipboardGet c use -> Register.clipboardGet (cfgClipboardProviders config) c use
      -- Every plugin, on or off; ret switches the chosen ones (ADR plugin-api).
      PluginCommand Nothing ->
        let on = map plName (cfgPlugins config)
            item p
              | plName p `elem` on = pickerItem (plName p) (PickValue ("-" <> plName p)) ("on   " <> plDoc p)
              | otherwise = pickerItem (plName p) (PickValue ("+" <> plName p)) ("off  " <> plDoc p)
            title = maybe "plugins" (\k -> "plugins (" <> k <> " switches on / off)") (keyFor (cfgKeyHints config) (InMode Picking) "picker_accept")
         in Command.openPicker (newPicker title (map item (cfgAllPlugins config))) {pkPrimary = "plugin_toggle"}
      OpenConfig -> do
        path <- liftIO configPath
        exists <- liftIO (doesFileExist path)
        if exists
          then File.openFile path
          else do
            -- A new file, with the defaults to start from (saved with :w).
            modify' (openBuffer ((newDocument (Just path) (Buffer.fromText (defaultConfigTextFor (cfgAllPlugins config)))) {docDirty = True}))
            Command.info "a new config file with the defaults: change what you like, then :w and :config-reload"
      RunAction inv -> either failWith boundRun (bindInvocation (cfgActions config) inv)
      ReplayKeys keys -> gets edReplaying >>= \depth -> if depth >= 20 then failWith "keys replaying themselves: stopped" else do
        modify' (\e -> e {edReplaying = edReplaying e + 1})
        mapM_ (handle config . EvKey) keys
        modify' (\e -> e {edReplaying = edReplaying e - 1})
      OpenPalette -> modify' $ \e ->
        e {edPicker = Just (newPicker "commands" (paletteItems config (keymapMode e))) {pkColumns = ("name", "description")}, edMode = Picking}

-- | A digit typed before a key sequence, in normal or select mode, adds to
-- the count (@1 2 j@ moves 12 lines). @0@ only continues a count, and a
-- digit the keymap binds keeps its binding.
countDigit :: Editor -> Keymap Bound -> Key -> Maybe Int
countDigit ed keymap key = case key of
  Key (KChar c) mods
    | Set.null mods
    , isDigit c
    , null (edPending ed)
    , keymapMode ed `elem` [Normal, Select, Directory, TerminalNormal]
    , c /= '0' || isJust (edCount ed)
    , NoMatch <- resolve keymap [key] ->
        Just (min maxCount (maybe 0 (* 10) (edCount ed) + digitToInt c))
  _ -> Nothing
  where
    maxCount = 1000000

-- | Once the editor is out of insert mode, the edits made since the last
-- commit become one undo step. A whole insert session therefore undoes at
-- once.
commitOutsideInsert :: Command.EditorM ()
commitOutsideInsert = do
  mode <- gets edMode
  unless (mode == Insert) $
    Command.modifyDoc (\d -> d {docHistory = History.commit (docHistory d)})
