-- | Selecting by syntax (ADR syntax-tree), as in Helix: the pure part.
-- Given the nodes around a selection ('Him.Syntax.stAround', the smallest
-- first) or the text objects of a kind ('Him.Syntax.stObjects'), these
-- pick the span to select. A span is a start position and the position
-- after the end, as the tree gives them.
module Him.SyntaxSelect
  ( Span
  , rangeSpan
  , spanRange
  , expandSpan
  , shrinkSpan
  , siblingSpan
  , siblingSpans
  , childSpans
  , objectAt
  , nextObject
  , syntaxObjects
  ) where

import Data.List (sortOn)
import Data.Maybe (listToMaybe)
import Data.Ord (Down (..))
import Data.Text (Text)
import Him.Buffer (Buffer, endPos, nextPos, prevPos)
import Him.Position (Pos)
import Him.Selection (Range (..), rangeEnd, rangeStart)
import Him.Syntax (SyntaxNode (..))

-- | From a position up to (not including) another.
type Span = (Pos, Pos)

-- | The text a range covers: up to the position after its end.
rangeSpan :: Buffer -> Range -> Span
rangeSpan b r = (rangeStart r, if rangeEnd r == endPos b then endPos b else nextPos b (rangeEnd r))

-- | A range over a span, facing the way another range faces (its head
-- before its anchor: backwards).
spanRange :: Buffer -> Range -> Span -> Range
spanRange b old (from, to)
  | rangeHead old < rangeAnchor old = Range end from Nothing
  | otherwise = Range from end Nothing
  where
    end = if to > from then prevPos b to else from

nodeSpan :: SyntaxNode -> Span
nodeSpan n = (snFrom n, snTo n)

-- | @A-o@: the smallest node around the span that is larger than it.
expandSpan :: Span -> [SyntaxNode] -> Maybe Span
expandSpan sp@(from, to) chain =
  listToMaybe [nodeSpan n | n <- chain, nodeSpan n /= sp, snFrom n <= from, snTo n >= to]

-- | @A-i@ (when there is no expansion to go back to): the first child of
-- the node the span is.
shrinkSpan :: Span -> [SyntaxNode] -> Maybe Span
shrinkSpan sp = \case
  n : _ | nodeSpan n == sp -> listToMaybe (snChildren n)
  _ -> Nothing

-- | @A-n@ / @A-p@: the next (or previous) sibling of the smallest node
-- around the span; a node without one goes to its parent's.
siblingSpan :: Bool -> [SyntaxNode] -> Maybe Span
siblingSpan forward chain = go (zip chain (drop 1 chain))
  where
    go [] = Nothing
    go ((n, parent) : rest) = maybe (go rest) Just (beside (nodeSpan n) (snChildren parent))
    beside s kids
      | s `notElem` kids = Nothing
      | forward = listToMaybe (drop 1 (dropWhile (/= s) kids))
      | otherwise = listToMaybe (reverse (takeWhile (/= s) kids))

-- | @A-a@: the smallest node around the span and its siblings (its
-- parent's children).
siblingSpans :: [SyntaxNode] -> [Span]
siblingSpans = \case
  _ : parent : _ -> snChildren parent
  [n] -> [nodeSpan n]
  [] -> []

-- | @A-I@: the children of the smallest node around the span.
childSpans :: [SyntaxNode] -> [Span]
childSpans = \case
  n : _ -> snChildren n
  [] -> []

-- | The innermost object around a position (Helix's text objects).
objectAt :: Pos -> [Span] -> Maybe Span
objectAt p objects = listToMaybe (sortOn (\(a, b) -> (Down a, b)) [o | o@(a, b) <- objects, a <= p, p < b])

-- | The first object starting after a position, or (backwards) the last
-- one ending before it, as Helix's @]f@ / @[f@ pick them.
nextObject :: Bool -> Pos -> [Span] -> Maybe Span
nextObject forward p objects
  | forward = listToMaybe (sortOn (\(a, b) -> (a, Down b)) [o | o@(a, _) <- objects, a > p])
  | otherwise = listToMaybe (sortOn (\(a, b) -> (Down b, a)) [o | o@(_, b) <- objects, b < p])

-- | The text objects a syntax tree knows: the key after @m i@, @m a@,
-- @m n@ and @m p@, the name the text object queries use, and what it is.
-- Helix's keys, except @C@ for comments (@c@ is the pair @<>@ here).
syntaxObjects :: [(Char, Text, Text)]
syntaxObjects =
  [ ('f', "function", "function (syntax)")
  , ('t', "class", "type: class, struct, enum… (syntax)")
  , ('a', "parameter", "argument or parameter (syntax)")
  , ('C', "comment", "comment (syntax)")
  , ('T', "test", "test (syntax)")
  , ('e', "entry", "entry of a list, a struct… (syntax)")
  ]
