-- | What was typed on the @:@ and search prompts, recalled with @up@ /
-- @down@. Only entries starting with the text typed before the first
-- @up@ are recalled, as in Vim. Kept between runs in the state directory
-- ('Him.Effect.SaveHistory').
module Him.PromptHistory
  ( HistoryKind (..)
  , historyFileName
  , Recall (..)
  , addEntry
  , recall
  , maxEntries
  , loadHistories
  , saveHistory
  ) where

import Control.Exception (IOException, try)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.IO qualified as TIO
import System.Directory (createDirectoryIfMissing)
import System.FilePath ((</>))
import Him.Paths (stateDir)

data HistoryKind = CommandHistory | SearchHistory
  deriving stock (Eq, Ord, Show, Enum, Bounded)

historyFileName :: HistoryKind -> FilePath
historyFileName = \case
  CommandHistory -> "command"
  SearchHistory -> "search"

-- | A walk through the history: the text typed before it started, and
-- how far back it is (1 is the newest match).
data Recall = Recall
  { rcPrefix :: !Text
  , rcDepth :: !Int
  }
  deriving stock (Eq, Show)

maxEntries :: Int
maxEntries = 500

-- | Entries are newest first, without duplicates or blank ones.
addEntry :: Text -> [Text] -> [Text]
addEntry t entries
  | T.null (T.strip t) = entries
  | otherwise = take maxEntries (t : filter (/= t) entries)

-- | Step back (@1@) or forward (@-1@) from where a walk is (or from the
-- typed text): the line to show and the walk, or 'Nothing' when there is
-- no older entry. Forward past the newest gives back the typed text.
recall :: Int -> Text -> Maybe Recall -> [Text] -> Maybe (Text, Maybe Recall)
recall step typed walk entries
  | depth <= 0 = (prefix, Nothing) <$ walk
  | otherwise = case drop (depth - 1) matches of
      e : _ -> Just (e, Just (Recall prefix depth))
      [] -> Nothing
  where
    prefix = maybe typed rcPrefix walk
    depth = maybe 0 rcDepth walk + step
    matches = filter (\e -> prefix `T.isPrefixOf` e && e /= prefix) entries

-- | @<state dir>/history/<kind>@: one entry a line, newest first.
historyPath :: HistoryKind -> IO FilePath
historyPath kind = (\d -> d </> "history" </> historyFileName kind) <$> stateDir

-- | The histories kept by earlier runs; a missing or unreadable file is
-- an empty history.
loadHistories :: IO (Map HistoryKind [Text])
loadHistories = Map.fromList <$> traverse load [minBound .. maxBound]
  where
    load kind = do
      path <- historyPath kind
      text <- either (const "") id <$> try @IOException (TIO.readFile path)
      pure (kind, take maxEntries (filter (not . T.null) (T.lines text)))

-- | Failing to write only loses the history.
saveHistory :: HistoryKind -> [Text] -> IO ()
saveHistory kind entries = do
  path <- historyPath kind
  _ <- try @IOException $ do
    dir <- (</> "history") <$> stateDir
    createDirectoryIfMissing True dir
    TIO.writeFile path (T.unlines entries)
  pure ()
