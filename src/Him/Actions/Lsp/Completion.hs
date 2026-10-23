-- | Completion while typing (the menu, accepting an item and its imports)
-- and signature help.
module Him.Actions.Lsp.Completion
  ( signatureLines
  , wordBeforeCursor
  , typedSince
  , requestCompletion
  , showCompletion
  , filterCompletion
  , moveCompletion
  , acceptCompletion
  , applyAdditional
  , completionHousekeeping
  , signatureHousekeeping
  , menuHousekeeping
  ) where

import Control.Monad.Trans.State.Strict (get, gets, modify')
import Data.IntMap.Strict qualified as IntMap
import Data.List (sortOn)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Him.Buffer qualified as Buffer
import Him.EditorM
import Him.Document (Document (..))
import Him.Options (Options (..))
import Him.Editor hiding (Severity (..))
import Him.Json hiding (path)
import Him.Json qualified as J
import Him.Lsp.Protocol hiding (request)
import Him.Lsp.State
import Him.Mode (Mode (..))
import Him.Picker (fuzzyScore)
import Him.Position (Pos (..))
import Him.Lsp.Edit
import Him.Edit (insertNewline)
import Him.Selection (Range (..), mapRanges, point, primary, rangeHead)
import Him.Actions.Lsp.Core

-- | The active signature, and the first line of its documentation.
signatureLines :: Value -> [Text]
signatureLines v = case key "signatures" v >>= asArray of
  Just sigs@(_ : _) ->
    let active = fromMaybe 0 (key "activeSignature" v >>= asInt)
        sig = sigs !! max 0 (min active (length sigs - 1))
        label = fromMaybe "" (key "label" sig >>= asText)
        doc = case key "documentation" sig of
          Just (JString t) -> t
          Just o -> fromMaybe "" (key "value" o >>= asText)
          Nothing -> ""
     in label : take 1 (filter (not . T.null) (T.lines doc))
  _ -> []

-- | Where the word before the cursor starts, and the word.
wordBeforeCursor :: Editor -> ((Int, Int), Text)
wordBeforeCursor ed =
  let d = edDoc ed
      Pos l c = rangeHead (primary (docSelection d))
      before = T.take c (Buffer.lineAt l (docBuffer d))
      word = T.takeWhileEnd isWordChar before
   in ((l, c - T.length word), word)

requestCompletion :: EditorM ()
requestCompletion = do
  ed <- get
  let (start, _) = wordBeforeCursor ed
      d = edDoc ed
  ask (PendingCompletion (docId d) (docVersion d) start) "textDocument/completion" []

-- | The text from where the completed word starts to the cursor, while the
-- cursor is on that line and not before it.
typedSince :: (Int, Int) -> Editor -> Maybe Text
typedSince (sl, sc) ed =
  let d = edDoc ed
      Pos l col = rangeHead (primary (docSelection d))
   in if l /= sl || col < sc then Nothing else Just (T.take (col - sc) (T.drop sc (Buffer.lineAt l (docBuffer d))))

-- | Show the menu filtered by what is typed now, nothing selected; closed
-- when nothing matches.
showCompletion :: Completion -> EditorM ()
showCompletion c = do
  ed <- get
  modify' $ \e ->
    e
      { edCompletion = case typedSince (cmStart c) ed of
          Just typed
            | shown@(_ : _) <- take 100 (filterCompletion typed (cmItems c)) ->
                Just c {cmShown = shown, cmSelected = Nothing, cmSeen = (docVersion (edDoc ed), typed)}
          _ -> Nothing
      }

-- | Items matching the typed text (fuzzy, on the filter text), best
-- first; the server's order breaks ties.
filterCompletion :: Text -> [CompletionItem] -> [CompletionItem]
filterCompletion typed items
  | T.null typed = sortOn ciSort items
  | otherwise =
      map snd . sortOn fst $
        [((score, ciSort i), i) | i <- items, Just score <- [fuzzyScore typed (ciFilter i)]]

-- | Select the next item (the previous with a negative step; from none,
-- the first or the last) and put it in the text in place of what was
-- typed, as Helix does. Typing on keeps it; @ret@ adds its imports.
moveCompletion :: Int -> EditorM ()
moveCompletion n =
  gets edCompletion >>= \case
    Just c | not (null (cmShown c)) -> do
      let count = length (cmShown c)
          i = case cmSelected c of
            Nothing -> if n > 0 then 0 else count - 1
            Just j -> (j + n) `mod` count
      replaceTyped c (ciInsert (cmShown c !! i))
      ed <- get
      modify' (\e -> e {edCompletion = Just c {cmSelected = Just i, cmSeen = (docVersion (edDoc ed), fromMaybe "" (typedSince (cmStart c) ed))}})
    _ -> pure ()

-- | Replace what was typed since the word's start, at every cursor.
replaceTyped :: Completion -> Text -> EditorM ()
replaceTyped c text = do
  ed <- get
  let Pos _ col = rangeHead (primary (docSelection (edDoc ed)))
      typedLength = col - snd (cmStart c)
  edit $ \b r ->
    let Pos hl hc = rangeHead r
        from = Pos hl (max 0 (hc - typedLength))
        (b', end) = Buffer.insertText from text (Buffer.deleteRange from (Pos hl hc) b)
     in (b', point end)
  -- An insertion, not typing: it must not open the menu again.
  markTyped

-- | Insert the selected item, with its imports. With none selected the
-- menu closes and the line breaks, as in Helix.
acceptCompletion :: EditorM ()
acceptCompletion =
  gets edCompletion >>= \case
    Nothing -> pure ()
    Just c -> do
      modify' (\e -> e {edCompletion = Nothing})
      case drop (fromMaybe (length (cmShown c)) (cmSelected c)) (cmShown c) of
        [] -> edit insertNewline
        item : _ -> do
          ed <- get
          replaceTyped c (ciInsert item)
          -- Imports and other edits elsewhere: given with the item, or asked
          -- for now if the server fills them in on request.
          enc <- currentEncoding
          d <- getDoc
          case (ciAdditional item, docLsp d) of
            (edits@(_ : _), _) -> modifyDoc (applyAdditional enc edits)
            ([], LspAttached at)
              | resolvable ed at ->
                  sendRequest (atServer at) (PendingCompletionResolve (docId d) (docVersion d)) "completionItem/resolve" (ciRaw item)
            _ -> pure ()
  where
    resolvable ed at =
      maybe False (\si -> J.path ["completionProvider", "resolveProvider"] (siCapabilities si) == Just (JBool True)) (Map.lookup (atServer at) (lsServers (edLsp ed)))

-- | Edits that come with a completion (an import at the top): applied to the
-- text, with the cursors moved down by the lines added above them.
applyAdditional :: Encoding -> [TextEdit] -> Document -> Document
applyAdditional enc edits d =
  let buf = applyTextEdits enc edits (docBuffer d)
      shift (Pos l c) = Pos (l + sum [T.count "\n" (teText e) - (fst (teEnd e) - fst (teStart e)) | e <- edits, fst (teEnd e) < l]) c
   in d
        { docBuffer = buf
        , docSelection = mapRanges (\r -> r {rangeAnchor = Buffer.clampPos buf (shift (rangeAnchor r)), rangeHead = Buffer.clampPos buf (shift (rangeHead r))}) (docSelection d)
        , docDirty = True
        , docVersion = docVersion d + 1
        }

-- | After every event in insert mode: keep the completion menu in step
-- with the typing, or open it on its own after a trigger character or the
-- second character of a word; and ask for signature help after its
-- trigger characters (closing it at @)@).
completionHousekeeping :: EditorM ()
completionHousekeeping = menuHousekeeping >> signatureHousekeeping

signatureHousekeeping :: EditorM ()
signatureHousekeeping = do
  ed <- get
  let d = edDoc ed
  case (edMode ed, docLsp d) of
    (Insert, LspAttached at)
      | optAutoSignatureHelp (edOptions ed)
      , docVersion d /= lsSignatureVersion (edLsp ed) -> do
          modify' (\e -> e {edLsp = (edLsp e) {lsSignatureVersion = docVersion d}})
          let Pos l c = rangeHead (primary (docSelection d))
              previous = T.takeEnd 1 (T.take c (Buffer.lineAt l (docBuffer d)))
              triggers = maybe [] siSignatureTriggers (Map.lookup (atServer at) (lsServers (edLsp ed)))
          if previous == ")"
            then modify' (\e -> e {edPopup = Nothing})
            else
              if not (T.null previous) && previous `elem` triggers
                then ask PendingSignature "textDocument/signatureHelp" []
                else pure ()
    _ -> pure ()

-- | As in Helix, the menu follows a typed word character or a backspace
-- and closes on any other key (a typed trigger character opens it again).
-- It opens by itself only after a typed character.
menuHousekeeping :: EditorM ()
menuHousekeeping = do
  ed <- get
  case edCompletion ed of
    Just c
      | edMode ed == Insert, cmDoc c == docId (edDoc ed) -> followTyping c
      | otherwise -> modify' (\e -> e {edCompletion = Nothing})
    Nothing -> pure ()
  autoComplete
  markTyped

followTyping :: Completion -> EditorM ()
followTyping c = do
  ed <- get
  let version = docVersion (edDoc ed)
      (seenVersion, seen) = cmSeen c
  case typedSince (cmStart c) ed of
    Just typed
      -- Nothing typed: a menu key, or an edit on another line.
      | typed == seen -> modify' (\e -> e {edCompletion = Just c {cmSeen = (version, typed)}})
      | version /= seenVersion, Just (before, ch) <- T.unsnoc typed, before == seen, isWordChar ch -> showCompletion c
      | version /= seenVersion, Just (before, _) <- T.unsnoc seen, before == typed -> showCompletion c
    _ -> modify' (\e -> e {edCompletion = Nothing})

autoComplete :: EditorM ()
autoComplete = do
  ed <- get
  let d = edDoc ed
      Pos l c = rangeHead (primary (docSelection d))
      (seenDoc, seenVersion, seenLine, seenCol, seenLength) = lsTyped (edLsp ed)
      typedOne =
        seenDoc == docId d && seenVersion /= docVersion d && seenLine == l && c == seenCol + 1 && Buffer.lineLength l (docBuffer d) == seenLength + 1
  case (edCompletion ed, docLsp d) of
    (Nothing, LspAttached at)
      | edMode ed == Insert
      , typedOne
      , optAutoCompletion (edOptions ed)
      , not (any isCompletion (IntMap.elems (lsPending (edLsp ed)))) -> do
          let (_, word) = wordBeforeCursor ed
              previous = T.takeEnd 1 (T.take c (Buffer.lineAt l (docBuffer d)))
              triggers = maybe [] siTriggers (Map.lookup (atServer at) (lsServers (edLsp ed)))
          if previous `elem` triggers || T.length word >= optCompletionTriggerLen (edOptions ed)
            then requestCompletion
            else pure ()
    _ -> pure ()
  where
    isCompletion = \case
      PendingCompletion {} -> True
      _ -> False

-- | Remember the cursor and its line, for 'autoComplete' to tell typing
-- from other changes.
markTyped :: EditorM ()
markTyped = modify' $ \e ->
  let d = edDoc e
      Pos l c = rangeHead (primary (docSelection d))
   in e {edLsp = (edLsp e) {lsTyped = (docId d, docVersion d, l, c, Buffer.lineLength l (docBuffer d))}}

-- * Commands
