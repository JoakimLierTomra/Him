-- | Syntax highlighting: one interface for every kind of highlighter
-- (ADR syntax-providers).
--
-- The editor knows only this module. A provider (tree-sitter, TextMate,
-- or a fake one in the tests) is a value of 'SyntaxProvider', listed in
-- the config ('Him.Config.cfgSyntaxProviders'); the first one that can
-- highlight a document's language is used. No provider type appears
-- anywhere else, so adding one is a new module plus an entry in that list.
module Him.Syntax
  ( SyntaxProvider (..)
  , SyntaxSession (..)
  , TextChange (..)
  , LineSpan (..)
  , SyntaxInfo (..)
  , SyntaxStatus (..)
  , SyntaxTree (..)
  , SyntaxNode (..)
  , SyntaxIndent (..)
  , noSyntax
  , startSyntax
  , flatten
  ) where

import Data.IntMap.Strict (IntMap)
import Data.IntMap.Strict qualified as IntMap
import Data.List (sortOn)
import Data.Text (Text)
import Him.Buffer (Buffer)
import Him.Language (Language)
import Him.Position (Pos)
import Him.Syntax.Span

-- | Something that can highlight some languages.
data SyntaxProvider = SyntaxProvider
  { spName :: !Text
  , spStart :: Language -> IO (Maybe SyntaxSession)
  -- ^ 'Nothing' when it has no definition for the language.
  }

-- | A running highlighter for one document. Its state (a parse tree, a
-- TextMate rule stack per line, …) stays inside.
data SyntaxSession = SyntaxSession
  { ssUpdate :: Int -> Buffer -> [TextChange] -> IO ()
  -- ^ A new version of the text, and the edits since the last one if
  -- known (empty: start over, e.g. after an undo).
  , ssHighlight :: Int -> Int -> IO (IntMap [LineSpan])
  -- ^ Spans for lines @[from, to]@, per line, sorted and not overlapping.
  , ssTree :: IO (Maybe SyntaxTree)
  -- ^ The structure of the last version given, for selecting by syntax
  -- (a provider that does not parse has none).
  , ssClose :: IO ()
  }

-- | The syntax tree of one version of a document (ADR syntax-tree). The
-- editor asks it directly, on its own thread: a copy that the provider's
-- session does not touch again. Positions are the buffer's (line,
-- character); an end position is exclusive.
data SyntaxTree = SyntaxTree
  { stVersion :: !Int
  -- ^ The document version it was parsed from.
  , stAround :: Pos -> Pos -> IO [SyntaxNode]
  -- ^ The named nodes containing the text between two positions: the
  -- smallest first, then the ones around it up to the whole file.
  , stObjects :: Text -> Pos -> Pos -> IO [(Pos, Pos)]
  -- ^ The text objects of a kind (@function.around@, @class.inside@…, as
  -- the language's text object query names them) that touch the text
  -- between two positions, sorted by where they start.
  , stIndents :: !Bool
  -- ^ Whether the language has an indent query ('stIndent').
  , stIndent :: Int -> Pos -> Bool -> IO (Maybe SyntaxIndent)
  -- ^ The indentation the language's indent query gives the line at a
  -- position (the first character on it), or (with 'True') a new line
  -- started there, with the text after the position moved onto it; tabs
  -- are as wide as the number given. 'Nothing' without an indent query.
  , stReparse :: Int -> Buffer -> IO SyntaxTree
  -- ^ The tree of another version of the text, parsed now.
  }

-- | Trees compare by version (the same version parses to the same tree).
instance Eq SyntaxTree where
  a == b = stVersion a == stVersion b

instance Show SyntaxTree where
  show t = "<syntax tree of version " <> show (stVersion t) <> ">"

-- | What 'stIndent' says about a line.
data SyntaxIndent
  = -- | This many levels (it can be less than none).
    IndentLevels !Int
  | -- | Keep the indentation of the line the position is on: it is inside
    -- something whose whitespace is its content (a string, a comment).
    IndentAsIs
  deriving stock (Eq, Show)

-- | A node of a 'SyntaxTree': where it starts and ends (exclusive), and
-- where its named children do.
data SyntaxNode = SyntaxNode
  { snFrom :: !Pos
  , snTo :: !Pos
  , snChildren :: ![(Pos, Pos)]
  }
  deriving stock (Eq, Show)

-- | An edit, for providers that can update incrementally: the text between
-- the two positions (line, column) was replaced by the new text.
data TextChange = TextChange
  { tcFrom :: !(Int, Int)
  , tcTo :: !(Int, Int)
  , tcText :: !Text
  }
  deriving stock (Eq, Show)

data SyntaxStatus
  = -- | Not looked at yet.
    SyntaxUnknown
  | SyntaxStarting
  | -- | No language, or no provider for it.
    SyntaxNone
  | -- | Highlighted by this provider.
    SyntaxActive !Text
  deriving stock (Eq, Show)

-- | A document's highlighting, as far as the editor knows it.
data SyntaxInfo = SyntaxInfo
  { siStatus :: !SyntaxStatus
  , siLanguage :: !(Maybe Text)
  , siSpans :: !(IntMap [LineSpan])
  , siVersion :: !Int
  -- ^ The document version the spans are for (-1: none).
  , siFrom :: !Int
  , siTo :: !Int
  -- ^ The lines the spans cover.
  , siPending :: !Bool
  -- ^ A highlight job is running.
  , siTree :: !(Maybe SyntaxTree)
  -- ^ The latest syntax tree (it may be for an older version).
  }
  deriving stock (Eq, Show)

noSyntax :: SyntaxInfo
noSyntax = SyntaxInfo SyntaxUnknown Nothing IntMap.empty (-1) 0 (-1) False Nothing

-- | Try the providers in order.
startSyntax :: [SyntaxProvider] -> Language -> IO (Maybe (Text, SyntaxSession))
startSyntax [] _ = pure Nothing
startSyntax (p : ps) lang =
  spStart p lang >>= \case
    Just session -> pure (Just (spName p, session))
    Nothing -> startSyntax ps lang

-- | Make spans of one line sorted and non-overlapping. Where spans
-- overlap, the earlier one in the list wins (providers list their most
-- important matches first).
flatten :: [LineSpan] -> [LineSpan]
flatten spans = merge (sortOn lsStart (go [] spans))
  where
    -- Cut each span around the ones already taken.
    go taken [] = taken
    go taken (s : rest) = go (taken <> cut s taken) rest
    cut s [] = [s | lsStart s < lsEnd s]
    cut s (t : ts)
      | lsEnd s <= lsStart t || lsEnd t <= lsStart s = cut s ts
      | otherwise =
          concatMap (`cut` ts) [s {lsEnd = lsStart t}, s {lsStart = lsEnd t}]
    merge (a : b : rest)
      | lsEnd a == lsStart b && lsScope a == lsScope b = merge (a {lsEnd = lsEnd b} : rest)
      | otherwise = a : merge (b : rest)
    merge xs = xs
