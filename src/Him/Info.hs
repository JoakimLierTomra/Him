-- | The info box: what can be typed next (see 'InfoBox').
--
-- After a prefix key (@g@, @space@) it lists the keys that may follow and
-- what they do, like Helix's autoinfo. On the @:@ line it lists the
-- commands matching the typed name, or the candidates of the last @tab@.
-- It is recomputed after every key from the editor state and the config,
-- so it never goes stale.
module Him.Info
  ( refreshInfo
  , keyInfo
  , exInfo
  , commandMenuName
  , registerRows
  , awaitInfo
  ) where

import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Him.Action
import Him.Config (Config (..), pluginOn)
import Him.Editor
import Him.Ex (ExCommand (..))
import Him.Key (showKey, showKeys)
import Him.Keymap (children, lookupPrefix)
import Him.Mode (Mode (..))
import Him.TextObject (objectKeys, pairKeys)
import Him.SyntaxSelect (syntaxObjects)

refreshInfo :: Config -> Editor -> Editor
refreshInfo config ed = ed {edInfo = box}
  where
    box = case (edPending ed, edMode ed, edPrompt ed) of
      _ | Just w <- edAwait ed, w `elem` [AwaitRegister, AwaitInsertRegister] ->
            Just (InfoBox "registers" (registerRows ed <> specials) BottomRight Nothing False)
      _ | Just w <- edAwait ed, Just b <- awaitInfo w -> Just b
      (_ : _, _, _) -> keyInfo config ed
      ([], CmdLine, ExPrompt _) | pluginOn commandMenuName config -> exInfo (cfgExCommands config) ed
      _ -> Nothing

-- | The plugin that shows the @:@ line's list ("Him.Actions.CommandLine").
commandMenuName :: T.Text
commandMenuName = "command-menu"

-- | The keys that can follow the pending ones.
keyInfo :: Config -> Editor -> Maybe InfoBox
keyInfo config ed = do
  keymap <- Map.lookup (keymapMode ed) (cfgKeymaps config)
  sub <- lookupPrefix keymap pending
  pure
    InfoBox
      { infoTitle = fromMaybe (showKeys pending) (Map.lookup pending names) <> sticky
      , infoRows = [(showKey k, describe k b) | (k, b) <- children sub]
      , infoPlace = BottomRight
      , infoSelected = Nothing
      , infoMenu = False
      }
  where
    pending = edPending ed
    sticky = maybe "" (const " (sticky)") (edSticky ed)
    names = cfgPrefixNames config
    describe k = \case
      Just bound -> boundDoc (boundInvocation bound)
      Nothing -> "+" <> fromMaybe "more" (Map.lookup (pending <> [k]) names)
    boundDoc inv = case lookupAction (invAction inv) (cfgActions config) of
      Just a
        | null (invArgs inv) -> actDoc a
        | otherwise -> actDoc a <> " (" <> T.unwords (invArgs inv) <> ")"
      Nothing -> renderInvocation inv

-- | The candidates for the word being typed: the commands it could be,
-- or the argument's. @tab@ steps through the same list, the one on the line
-- highlighted. Without candidates: the command's description.
exInfo :: [ExCommand] -> Editor -> Maybe InfoBox
exInfo table ed
  | Just cc <- edCompletions ed, not (null (ccRows cc)) = completeBox cc
  | T.null rest = case matching of
      [] -> Nothing
      cs -> Just (InfoBox "commands" (map row cs) BottomLeft Nothing True)
  | otherwise = case [c | c <- table, name `elem` exNames c] of
      c : _ -> Just (InfoBox "command" [row c] BottomLeft Nothing False)
      [] -> Nothing
  where
    (name, rest) = T.break (== ' ') (edCmdLine ed)
    matching = [c | c <- table, any (name `T.isPrefixOf`) (exNames c)]
    row c = (T.intercalate ", " (exNames c), exDoc c)
    completeBox cc = Just (InfoBox (if T.null rest then "commands" else "complete") (ccRows cc) BottomLeft (ccSelected cc) True)

-- | While match mode waits for a key (@m i@, @m a@, @m s@, @m d@, @m r@):
-- the keys it takes. A find (@f@, @t@) and @r@ take any character, so they
-- have none.
awaitInfo :: Await -> Maybe InfoBox
awaitInfo = \case
  AwaitObject True -> box "select inside" (objectKeys <> syntaxKeys)
  AwaitObject False -> box "select around" (objectKeys <> syntaxKeys)
  AwaitGotoObject True -> box "select the next" syntaxKeys
  AwaitGotoObject False -> box "select the previous" syntaxKeys
  AwaitSurround -> box "surround with" (pairKeys <> [other])
  AwaitDeleteSurround -> box "delete the pair" (closest : pairKeys <> [other])
  AwaitReplaceSurround -> box "replace the pair" (closest : pairKeys <> [other])
  AwaitReplaceSurroundWith c -> box ("replace " <> T.singleton c <> " with") (pairKeys <> [other])
  AwaitFind {} -> Nothing
  AwaitReplaceChar -> Nothing
  AwaitRegister -> Nothing
  AwaitInsertRegister -> Nothing
  where
    closest = ('m', "the closest pair")
    syntaxKeys = [(k, what) | (k, _, what) <- syntaxObjects]
    other = ('…', "any other character, on both sides")
    box title keys = Just (InfoBox title [(T.singleton k, doc) | (k, doc) <- keys] BottomRight Nothing False)

-- | The registers that hold something, @\"@ first, each with the start of
-- its text (a register yanked from several ranges says how many).
registerRows :: Editor -> [(T.Text, T.Text)]
registerRows ed = [(T.singleton c, preview vs) | (c, vs) <- order (Map.toList (edRegisters ed))]
  where
    order rs = [r | r@(c, _) <- rs, c == '"'] <> [r | r@(c, _) <- rs, c /= '"']
    preview vs =
      let n = length vs
          count = if n > 1 then "[" <> T.pack (show n) <> "] " else ""
          flat = T.concatMap visible (T.intercalate " " vs)
       in count <> if T.length flat > width then T.take (width - 1) flat <> "…" else flat
    visible = \case
      '\n' -> "⏎"
      '\t' -> "→"
      c -> T.singleton c
    width = 50

-- | The registers that need no yank first, listed after @\"@.
specials :: [(T.Text, T.Text)]
specials = [("+", "system clipboard"), ("*", "primary selection"), ("_", "discard (black hole)")]
