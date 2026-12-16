{-# LANGUAGE TemplateHaskell #-}

-- | What him carries of @runtime/@ (ADR grammar-setup), so a new install
-- needs no other editor's files: the grammar list (which repository and
-- revision each tree-sitter grammar is built from), every language's
-- @highlights.scm@, @textobjects.scm@ and @indents.scm@, and Helix's
-- themes but the GPL ones (ADR helix-themes).
-- All come from Helix (MPL-2.0, @runtime/queries/LICENSE@; some themes MIT,
-- @runtime/themes/licenses/@) through @dev/sync-helix-runtime.py@.
module Him.Embedded
  ( grammarListSource
  , embeddedQueries
  , embeddedTextObjects
  , embeddedIndents
  , embeddedThemes
  ) where

import Data.Map.Lazy (Map)
import Data.Map.Lazy qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Him.Embedded.TH (embedQueries, embedText, embedThemes)

-- | @runtime/grammars.toml@.
grammarListSource :: Text
grammarListSource = T.pack $(embedText "runtime/grammars.toml")

-- | Each language's @highlights.scm@, by the language's query directory name.
-- Lazy: a lookup packs only the query it finds (a strict map packed all
-- 3 MB of them when the first file was highlighted).
embeddedQueries :: Map Text Text
embeddedQueries = Map.fromList [(T.pack lang, T.pack q) | (lang, q) <- $(embedQueries "runtime/queries" "highlights.scm")]

-- | Each language's @textobjects.scm@ (ADR syntax-tree), as 'embeddedQueries'.
embeddedTextObjects :: Map Text Text
embeddedTextObjects = Map.fromList [(T.pack lang, T.pack q) | (lang, q) <- $(embedQueries "runtime/queries" "textobjects.scm")]

-- | Each language's @indents.scm@ (ADR syntax-tree), as 'embeddedQueries'.
embeddedIndents :: Map Text Text
embeddedIndents = Map.fromList [(T.pack lang, T.pack q) | (lang, q) <- $(embedQueries "runtime/queries" "indents.scm")]

-- | Each theme file, by the theme's name. Lazy, as 'embeddedQueries'.
embeddedThemes :: Map Text Text
embeddedThemes = Map.fromList [(T.pack name, T.pack t) | (name, t) <- $(embedThemes "runtime/themes")]
