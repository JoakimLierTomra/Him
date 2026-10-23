-- | What the editor knows about language servers (ADR lsp-client): pure data, kept
-- in the 'Him.Editor.Editor' and each document; the processes themselves
-- live in the runtime.
module Him.Lsp.State
  ( LspState (..)
  , emptyLsp
  , ServerInfo (..)
  , Sync (..)
  , DocLsp (..)
  , Attachment (..)
  , Pending (..)
  , ShownDiagnostic (..)
  , Completion (..)
  , LspChange (..)
  , followChanges
  , shownDiagnostics
  , shownDiagnosticsIn
  ) where

import Data.IntMap.Strict (IntMap)
import Data.IntMap.Strict qualified as IntMap
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.List (sortOn)
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Him.Buffer (Buffer, lineAt, lineCount)
import Him.Json (Value)
import Him.Lsp.Protocol (CompletionItem, Diagnostic (..), Encoding (..), Severity, fromLspColumn)

-- | What the editor needs to know about a running server.
data ServerInfo = ServerInfo
  { siEncoding :: !Encoding
  , siTriggers :: ![Text]
  -- ^ Characters that start completion.
  , siSignatureTriggers :: ![Text]
  -- ^ Characters that ask for signature help.
  , siSync :: !Sync
  , siName :: !Text
  -- ^ The command, for messages.
  , siRoot :: !FilePath
  , siCapabilities :: !Value
  }
  deriving stock (Eq, Show)

-- | How the server wants text changes: not at all, whole, or as edits.
data Sync = SyncNone | SyncFull | SyncIncremental
  deriving stock (Eq, Show)

-- | A document's link to a server.
data DocLsp
  = LspUnknown
  | LspStarting
  | -- | No server for this document (no language, none configured, or it
    -- failed).
    LspNone
  | LspAttached !Attachment
  deriving stock (Eq, Show)

data Attachment = Attachment
  { atServer :: !Text
  , atPath :: !FilePath
  -- ^ Absolute, as the server knows it.
  , atLanguageId :: !Text
  , atSent :: !Int
  -- ^ The version last sent (@-1@: not opened yet).
  , atSentText :: !(Maybe Buffer)
  -- ^ The text last sent, to compute the next change from.
  , atSaves :: !Int
  -- ^ The document's save count last reported (@didSave@).
  , atChanges :: ![(Int, [LspChange])]
  -- ^ The last changes sent, newest first, with the version each made:
  -- diagnostics published for an older version follow them to the text
  -- the server has now.
  }
  deriving stock (Eq, Show)

-- | A change in the server's units: where it starts and ends in the old
-- text, and where its new text ends.
data LspChange = LspChange !(Int, Int) !(Int, Int) !(Int, Int)
  deriving stock (Eq, Show)

-- | A request waiting for its reply, and what to do with it.
data Pending
  = PendingHover
  | -- | Definitions, references, …: the picker's title.
    PendingLocations !Text
  | -- | Document, its version, and where the completed word starts.
    PendingCompletion !Int !Int !(Int, Int)
  | PendingRename
  | -- | Document and version formatted.
    PendingFormat !Int !Int
  | PendingCodeActions
  | -- | A code action asked to be completed (@codeAction/resolve@).
    PendingResolve
  | PendingSignature
  | -- | The document's path.
    PendingSymbols !FilePath
  | -- | An accepted completion's details (imports): document and the
    -- version right after the insertion.
    PendingCompletionResolve !Int !Int
  | -- | Workspace symbols for the picker of this generation and query.
    PendingWorkspaceSymbols !Int !Text
  | -- | An answer nothing waits for (e.g. @workspace/executeCommand@).
    PendingIgnore
  deriving stock (Eq, Show)

data LspState = LspState
  { lsServers :: !(Map Text ServerInfo)
  , lsPending :: !(IntMap Pending)
  -- ^ By request id.
  , lsDiagnostics :: !(Map FilePath [Diagnostic])
  -- ^ By absolute path, as the servers last published them.
  , lsTyped :: !(Int, Int, Int, Int, Int)
  -- ^ The current document, its version, the cursor's line and column and
  -- that line's length, as last looked at: automatic completion starts
  -- when one character was typed since, as in Helix.
  , lsSignatureVersion :: !Int
  -- ^ The same, for signature help.
  }
  deriving stock (Eq, Show)

emptyLsp :: LspState
emptyLsp = LspState Map.empty IntMap.empty Map.empty (-1, -1, 0, 0, 0) (-1)

-- | The completion menu in insert mode.
data Completion = Completion
  { cmDoc :: !Int
  , cmStart :: !(Int, Int)
  -- ^ Where the completed word starts (line, character column).
  , cmItems :: ![CompletionItem]
  -- ^ All the server offered.
  , cmShown :: ![CompletionItem]
  -- ^ Those matching what is typed now, best first.
  , cmSelected :: !(Maybe Int)
  -- ^ None until @tab@ picks one, which is then in the text, as in Helix.
  , cmSeen :: !(Int, Text)
  -- ^ The document version and the text from 'cmStart' to the cursor when
  -- last looked at, to tell typing from other keys.
  }
  deriving stock (Eq, Show)

-- | A diagnostic placed in the buffer: line, character columns, severity,
-- message.
data ShownDiagnostic = ShownDiagnostic
  { sdLine :: !Int
  , sdStart :: !Int
  , sdEnd :: !Int
  , sdSeverity :: !Severity
  , sdMessage :: !Text
  }
  deriving stock (Eq, Show)

-- | Diagnostics moved through changes (oldest first), as Helix does, so
-- they stay on their text until the server publishes again: a start in
-- replaced text goes after the new text, an end before it, and a range
-- the changes emptied is dropped.
followChanges :: [LspChange] -> [Diagnostic] -> [Diagnostic]
followChanges [] ds = ds
followChanges changes ds = mapMaybe move ds
  where
    move d
      | diagStart d == diagEnd d = Just d {diagStart = start, diagEnd = start}
      | start < end = Just d {diagStart = start, diagEnd = end}
      | otherwise = Nothing
      where
        start = foldl' (flip startThrough) (diagStart d) changes
        end = foldl' (flip endThrough) (diagEnd d) changes
    startThrough (LspChange from to new) p
      | p < from = p
      | p < to = new
      | otherwise = shift to new p
    endThrough (LspChange from to new) p
      | p <= from = p
      | p < to = from
      | otherwise = shift to new p
    -- After the change: on its last line, by as much as its end moved.
    shift (tl, tc) (nl, nc) (pl, pc)
      | pl == tl = (nl, nc + pc - tc)
      | otherwise = (pl + nl - tl, pc)

-- | A document's diagnostics in character columns, one per line they
-- cover, sorted by position. Columns are converted against the current
-- text (the positions follow edits, 'followChanges').
shownDiagnostics :: LspState -> DocLsp -> Buffer -> [ShownDiagnostic]
shownDiagnostics st doc buf = shownDiagnosticsIn st doc buf 0 maxBound

-- | The same for the lines @[from, to)@ only (what is on screen): the
-- others are skipped before any column is converted, so a frame costs the
-- visible diagnostics, not all of them (ADR per-key-work).
shownDiagnosticsIn :: LspState -> DocLsp -> Buffer -> Int -> Int -> [ShownDiagnostic]
shownDiagnosticsIn st doc buf from to = case doc of
  LspAttached (Attachment server path _ _ _ _ _) ->
    let enc = maybe Utf16 siEncoding (Map.lookup server (lsServers st))
        n = lineCount buf
     in sortOn (\sd -> (sdLine sd, sdStart sd)) $
          [ ShownDiagnostic l s e (diagSeverity d) (diagMessage d)
          | d <- Map.findWithDefault [] path (lsDiagnostics st)
          , let (sl, sc) = diagStart d
                (el, ec) = diagEnd d
          , sl < to && el >= from
          , l <- [max from (max 0 sl) .. min (to - 1) (min el (n - 1))]
          , let text = lineAt l buf
                s = if l == sl then fromLspColumn enc text sc else 0
                e0 = if l == el then fromLspColumn enc text ec else T.length text
                -- At least one character wide, so an empty range shows.
                e = max (s + 1) e0
          ]
  _ -> []
