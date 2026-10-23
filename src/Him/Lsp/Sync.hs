-- | Keeping a server's copy of a document current (ADR lsp-client): the messages
-- for opening, changing (incrementally when the server allows it), saving
-- and closing a document.
--
-- The server's copy is the buffer's text plus the final line break the
-- file has. Edits never touch that line break, so changes computed on the
-- buffer ('Him.Buffer.changeBetween') apply to the server's copy as they
-- are.
module Him.Lsp.Sync
  ( syncMessages
  , closeEffects
  ) where

import Data.Text qualified as T
import Him.Buffer qualified as Buffer
import Him.Document (Document (..))
import Him.Effect (Effect (..))
import Him.Json
import Him.Lsp.Protocol
import Him.Lsp.State
import Him.Position (Pos (..))

-- | What to send so the server has the document as it is now, and the
-- attachment afterwards (with the change logged). Nothing when it is
-- current.
syncMessages :: Maybe ServerInfo -> Attachment -> Document -> ([Value], Attachment)
syncMessages info at d = (opened <> saved, at')
  where
    uri = JString (pathToUri (atPath at))
    version = JInt (fromIntegral (docVersion d))
    fullText = Buffer.toText (docBuffer d) <> if docTrailingNewline d then "\n" else ""
    sync = maybe SyncFull siSync info
    enc = maybe Utf16 siEncoding info
    changed = case atSentText at of
      Just previous | atSent at /= docVersion d -> (,) previous <$> Buffer.changeBetween previous (docBuffer d)
      _ -> Nothing
    opened = case atSentText at of
      _ | atSent at == docVersion d -> []
      Nothing ->
        [ notification "textDocument/didOpen" $
            object [("textDocument", object [("uri", uri), ("languageId", JString (atLanguageId at)), ("version", version), ("text", JString fullText)])]
        ]
      Just _ -> case (sync, changed) of
        (SyncNone, _) -> []
        (SyncFull, _) -> [change [object [("text", JString fullText)]]]
        (SyncIncremental, Nothing) -> []
        (SyncIncremental, Just (previous, (from, to, text))) ->
          [change [object [("range", object [("start", position previous from), ("end", position previous to)]), ("text", JString text)]]]
    change events = notification "textDocument/didChange" $ object [("textDocument", object [("uri", uri), ("version", version)]), ("contentChanges", JArray events)]
    lspPos buf (Pos l c) = (l, toLspColumn enc (Buffer.lineAt l buf) c)
    position buf p = let (l, c) = lspPos buf p in object [("line", JInt (fromIntegral l)), ("character", JInt (fromIntegral c))]
    logged = case changed of
      Just (previous, (from, to, text)) -> (docVersion d, lspChanges previous from to text) : take 99 (atChanges at)
      Nothing -> atChanges at
    width t = toLspColumn enc t (T.length t)
    -- The change for diagnostics to follow. Edits on several lines (a
    -- rename, many cursors) come as one span from the first to the last;
    -- when it keeps the line count, it is split into each changed line's
    -- own change, so text between the edits keeps its diagnostics.
    lspChanges previous from@(Pos fl _) to@(Pos tl _) text
      | T.count "\n" text == tl - fl =
          [ LspChange (l, width (T.take p old)) (l, width (T.take (T.length old - q) old)) (l, width (T.take (T.length new - q) new))
          | l <- [fl .. tl]
          , let old = Buffer.lineAt l previous
                new = Buffer.lineAt l (docBuffer d)
          , old /= new
          , let p = maybe 0 (\(c, _, _) -> T.length c) (T.commonPrefixes old new)
                q = length (takeWhile id (zipWith (==) (T.unpack (T.reverse (T.drop p old))) (T.unpack (T.reverse (T.drop p new)))))
          ]
      | otherwise =
          let start@(sl, sc) = lspPos previous from
              new = case T.splitOn "\n" text of
                [one] -> (sl, sc + width one)
                parts -> (sl + length parts - 1, width (last parts))
           in [LspChange start (lspPos previous to) new]
    saved =
      [ notification "textDocument/didSave" (object [("textDocument", object [("uri", uri)])])
      | atSaves at /= docSaves d
      ]
    at' = at {atSent = docVersion d, atSentText = Just (docBuffer d), atSaves = docSaves d, atChanges = logged}

-- | Tell a document's server that it is closed.
closeEffects :: Document -> [Effect]
closeEffects d = case docLsp d of
  LspAttached at | atSent at >= 0 ->
    [LspSend (atServer at) (notification "textDocument/didClose" (object [("textDocument", object [("uri", JString (pathToUri (atPath at)))])]))]
  _ -> []
