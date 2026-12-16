-- | Selecting by syntax (ADR syntax-tree), as in Helix: growing and
-- shrinking the selection to the syntax nodes around it, its siblings and
-- children, the text objects of the language's queries (@m i f@, @m a t@,
-- @m n f@), and the indentation of new lines. The tree is the provider's
-- ("Him.Syntax"); the choices are "Him.SyntaxSelect".
module Him.Actions.SyntaxTree
  ( actions
  , currentTree
  , treeForIndent
  , selectSyntaxObject
  , gotoSyntaxObject
  , newLineIndent
  ) where

import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.State.Strict (gets, modify')
import Data.Char (isSpace)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Him.Action
import Him.Buffer (Buffer)
import Him.Buffer qualified as Buffer
import Him.Document (Document (..))
import Him.Editor (Await (..), Editor (..))
import Him.EditorM
import Him.Indent (Indent (..), indentUnit)
import Him.Mode (Mode (..))
import Him.Position (Pos (..))
import Him.Selection
import Him.Syntax
import Him.SyntaxSelect

actions :: [Action]
actions =
  [ simple "expand_selection" GSelection "Grow each selection to the syntax node around it (A-i goes back)" expand
  , simple "shrink_selection" GSelection "Shrink each selection back, or to the first syntax node inside it" shrink
  , simple "select_next_sibling" GSelection "Select the next syntax node beside each selection's" (sibling True)
  , simple "select_prev_sibling" GSelection "Select the previous syntax node beside each selection's" (sibling False)
  , simple "select_all_siblings" GSelection "Select the syntax node of each selection and all the nodes beside it" $
      eachNode (\_ _ chain -> siblingSpans chain)
  , simple "select_all_children" GSelection "Select the syntax nodes inside each selection's node" $
      eachNode (\_ _ chain -> childSpans chain)
  , simple "goto_next_textobject" GSelection "Select the next function, type, argument… (the next key names it: f t a C T e)" $
      modify' (\e -> e {edAwait = Just (AwaitGotoObject True)})
  , simple "goto_prev_textobject" GSelection "Select the previous function, type, argument… (the next key names it: f t a C T e)" $
      modify' (\e -> e {edAwait = Just (AwaitGotoObject False)})
  ]
    <> concat
      [ [ simple ("goto_next_" <> name) GSelection ("Select the next " <> what) (gotoSyntaxObject True key)
        , simple ("goto_prev_" <> name) GSelection ("Select the previous " <> what) (gotoSyntaxObject False key)
        ]
      | (key, name, what) <- syntaxObjects
      ]

-- | The current document's syntax tree, for its current text: the one the
-- highlighter left, parsed again here when the text has moved on. Says
-- why when there is none.
currentTree :: EditorM (Maybe SyntaxTree)
currentTree = do
  d <- getDoc
  case siTree (docSyntax d) of
    Just t
      | stVersion t == docVersion d -> pure (Just t)
      | otherwise -> do
          t' <- liftIO (stReparse t (docVersion d) (docBuffer d))
          modifyDoc (\doc -> doc {docSyntax = (docSyntax doc) {siTree = Just t'}})
          pure (Just t')
    Nothing -> Nothing <$ failWith (why (siStatus (docSyntax d)))
  where
    why = \case
      SyntaxStarting -> "the syntax tree is not ready yet"
      SyntaxUnknown -> "the syntax tree is not ready yet"
      _ -> "no syntax tree for this buffer (it needs a tree-sitter grammar: him --grammar)"

-- | The tree for indenting, quietly: none without a tree or an indent
-- query (then the text is not parsed again either).
treeForIndent :: EditorM (Maybe SyntaxTree)
treeForIndent = do
  d <- getDoc
  case siTree (docSyntax d) of
    Just t | stIndents t -> currentTree
    _ -> pure Nothing

withTree :: (SyntaxTree -> EditorM ()) -> EditorM ()
withTree k = currentTree >>= mapM_ k

-- | Replace each range with the spans a choice makes from the nodes
-- around it (several spans: several ranges); a range without any stays.
eachNode :: (Buffer -> Range -> [SyntaxNode] -> [Span]) -> EditorM ()
eachNode choose =
  withTree $ \tree -> do
    d <- getDoc
    let b = docBuffer d
    new <- liftIO $ traverse (\r -> let (from, to) = rangeSpan b r in (\chain -> (r, choose b r chain)) <$> stAround tree from to) (ranges (docSelection d))
    setRanges [spanRange b r sp | (r, sps) <- new, sp <- if null sps then [rangeSpan b r] else sps]

-- | Make these the ranges, the primary one where the old primary range
-- became (its first).
setRanges :: [Range] -> EditorM ()
setRanges rs = modifyDoc $ \d ->
  d {docSelection = normalize (fromMaybe (docSelection d) (fromRanges rs 0))}

-- | @A-o@: each range grows to the node around it. The selection before
-- is kept, for @A-i@.
expand :: EditorM ()
expand = do
  before <- docSelection <$> getDoc
  eachNode (\b r chain -> maybe [] pure (expandSpan (rangeSpan b r) chain))
  after <- docSelection <$> getDoc
  modifyDoc $ \d ->
    d
      { docExpansions = case docExpansions d of
          _ | after == before -> docExpansions d
          Just (lastMade, earlier) | lastMade == before -> Just (after, before : earlier)
          _ -> Just (after, [before])
      }

-- | @A-i@: back to the selection an @A-o@ grew from, else each range to
-- the first node inside it.
shrink :: EditorM ()
shrink = do
  d <- getDoc
  case docExpansions d of
    Just (lastMade, previous : earlier) | lastMade == docSelection d ->
      modifyDoc (\doc -> doc {docSelection = previous, docExpansions = if null earlier then Nothing else Just (previous, earlier)})
    _ -> eachNode (\b r chain -> maybe [] pure (shrinkSpan (rangeSpan b r) chain))

-- | @A-n@ / @A-p@.
sibling :: Bool -> EditorM ()
sibling forward = eachNode (\_ _ chain -> maybe [] pure (siblingSpan forward chain))

-- | @m i@ / @m a@ with a syntax object's key: the innermost such object
-- around each cursor. 'False' when the key names none.
selectSyntaxObject :: Bool -> Char -> EditorM Bool
selectSyntaxObject inside key = case objectName key of
  Nothing -> pure False
  Just name -> True <$ do
    withTree $ \tree -> do
      d <- getDoc
      let b = docBuffer d
          kind = name <> if inside then ".inside" else ".around"
      found <- liftIO $ traverse (\r -> let h = rangeHead r in (r,) . objectAt h <$> stObjects tree kind h (Buffer.nextPos b h)) (ranges (docSelection d))
      if all ((== Nothing) . snd) found
        then failWith ("no " <> name <> " here")
        else setRanges [maybe r (spanRange b (point (Pos 0 0))) sp | (r, sp) <- found]

-- | @m n@ / @m p@ (and @goto_next_function@…): select the next (or
-- previous) object of a kind after each range, @<count>@ times; select
-- mode extends to it.
gotoSyntaxObject :: Bool -> Char -> EditorM ()
gotoSyntaxObject forward key = case objectName key of
  Nothing -> failWith ("no syntax object " <> T.singleton key <> " (f t a C T e)")
  Just name ->
    withTree $ \tree -> do
      d <- getDoc
      mode <- gets edMode
      let b = docBuffer d
          end = Buffer.endPos b
          -- Objects in growing windows of lines, so a near one is found
          -- without the whole file.
          search p = go (256 :: Int)
            where
              go n = do
                let (from, to)
                      | forward = (p, Pos (posLine p + n) 0)
                      | otherwise = (Pos (posLine p - n) 0, Buffer.nextPos b p)
                objects <- concat <$> mapM (\k -> stObjects tree (name <> k) from to) [".movement", ".around"]
                case nextObject forward p objects of
                  Just o -> pure (Just o)
                  Nothing
                    | (forward && posLine to > posLine end) || (not forward && posLine from <= 0) -> pure Nothing
                    | otherwise -> go (n * 8)
          step r = do
            found <- search (rangeHead r)
            pure $ case found of
              Nothing -> Nothing
              Just (from, to)
                | mode == Select -> Just (Range (rangeAnchor r) (if from < rangeAnchor r then from else Buffer.prevPos b to) Nothing)
                | forward -> Just (Range from (Buffer.prevPos b to) Nothing)
                | otherwise -> Just (Range (Buffer.prevPos b to) from Nothing)
      found <- liftIO (traverse step (ranges (docSelection d)))
      if all (== Nothing) found
        then failWith ("no " <> (if forward then "next " else "previous ") <> name)
        else setRanges (zipWith fromMaybe (ranges (docSelection d)) found)

objectName :: Char -> Maybe Text
objectName key = case [name | (k, name, _) <- syntaxObjects, k == key] of
  name : _ -> Just name
  [] -> Nothing

-- | The indentation for a new line started at a position (the text after
-- it moving onto the new line), as the language's indent query gives it,
-- relative to the nearest line above that has text, as Helix's hybrid
-- heuristic does. 'Nothing' without a tree or an indent query.
newLineIndent :: SyntaxTree -> Indent -> Buffer -> Pos -> IO (Maybe Text)
newLineIndent tree ind b pos =
  stIndent tree width pos True >>= \case
    Nothing -> pure Nothing
    Just IndentAsIs -> pure (Just (leading (posLine pos)))
    Just (IndentLevels n) ->
      case [l | l <- [min (posLine pos) (Buffer.lineCount b - 1), posLine pos - 1 .. 0], not (T.all isSpace (Buffer.lineAt l b))] of
        l : _ ->
          stIndent tree width (Pos l (T.length (leading l))) False >>= \case
            Just (IndentLevels m) -> pure (Just (adjust (leading l) (n - m)))
            _ -> pure (Just (levels n))
        [] -> pure (Just (levels n))
  where
    width = max 1 (indWidth ind)
    unit = indentUnit ind
    leading l = T.takeWhile (\c -> c == ' ' || c == '\t') (Buffer.lineAt l b)
    levels n = T.replicate (max 0 n) unit
    -- More levels are added; fewer cut the indentation to the width that
    -- leaves.
    adjust ws d
      | d >= 0 = ws <> T.replicate d unit
      | otherwise =
          let target = max 0 (cols ws - negate d * width)
           in T.pack (fit target (T.unpack ws))
    cols = foldl (\w c -> if c == '\t' then w + width - w `mod` width else w + 1) 0 . T.unpack
    fit target = go 0
      where
        go _ [] = []
        go w (c : cs) =
          let w' = if c == '\t' then w + width - w `mod` width else w + 1
           in if w' > target then [] else c : go w' cs
