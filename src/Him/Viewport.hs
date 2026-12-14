-- | Where text goes on screen, apart from how it is drawn: the gutter's
-- width, the rows a text area shows (soft wrap, a review's extra rows), the
-- cursor's row and column, and scrolling to keep the cursor in view.
--
-- Any front end that shows the buffer as rows of cells (the terminal's
-- "Him.Render", a GUI drawing a grid) lays out from here, and so do
-- "Him.Session" and actions that scroll, without depending on a front end
-- (ADR ui-layering).
module Him.Viewport
  ( gutterWidth
  , gutterWidthIn
  , signLane
  , focusedTextSize
  , cursorDisplayCol
  , screenRows
  , cursorRow
  , segmentsOf
  , ensureCursorVisible
  ) where

import Data.Maybe (isJust)
import Data.Text qualified as T
import Him.Buffer (lineAt, lineCount)
import Him.Document (DocKind (..), Document (..))
import Him.Editor (Editor (..), reviewFor, windowBoxes)
import Him.Options (LineNumbers (..), Options (..))
import Him.Position (Pos (..))
import Him.Review (DisplayRow (..), displayRowsWrapped, rowOfLine)
import Him.Selection (primary, rangeHead)
import Him.TextWidth (displayCol)
import Him.View (View (..), scrollToCursor)
import Him.Window (Box (..))

-- | Width of the gutter: a column for signs (when a plugin draws them), the
-- digits of the largest line number (at least three; none when line
-- numbers are off), and one column of padding.
gutterWidth :: Editor -> Int
gutterWidth ed = case docKind (edDoc ed) of
  -- The chat has no line numbers: a column for its bars (ADR chat-panel).
  ChatDoc _ -> 1
  -- A terminal's screen takes the whole width (ADR terminal).
  TermDoc _ -> 0
  -- An image takes its window's whole width (ADR images).
  ImageDoc _ -> 0
  _ -> signLane ed + numbers + 1
  where
    numbers = case optLineNumbers (edOptions ed) of
      LineNumbersOff -> 0
      _ -> max 3 (length (show (lineCount (docBuffer (edDoc ed)))))

-- | The gutter's width in a window of a width: none in very narrow ones.
gutterWidthIn :: Int -> Editor -> Int
gutterWidthIn width ed = if width > 20 then gutterWidth ed else 0

signLane :: Editor -> Int
signLane ed = if edSignLane ed then 1 else 0

-- | The focused window's text area: rows and columns (the window less its
-- status line and gutter).
focusedTextSize :: Editor -> (Int, Int)
focusedTextSize ed = (max 0 (height - 1), max 1 (width - gutterWidthIn width ed))
  where
    (height, width) = case lookup (edFocus ed) (windowBoxes ed) of
      Just b -> (boxHeight b, boxWidth b)
      Nothing -> (max 0 (fst (edSize ed) - 1), snd (edSize ed))

-- | Display column of the primary cursor.
cursorDisplayCol :: Editor -> Int
cursorDisplayCol ed = displayCol (optTabWidth (edOptions ed)) (lineAt l buf) c
  where
    buf = docBuffer (edDoc ed)
    Pos l c = rangeHead (primary (docSelection (edDoc ed)))

-- | The row (from the area's top) and column the primary cursor is drawn
-- at, in an area of a width and height showing lines from @top@.
cursorRow :: Editor -> Int -> Int -> Int -> Maybe (Int, Int)
cursorRow ed width top height
  | optSoftWrap (edOptions ed) =
      let k = min (segmentsOf ed width line - 1) (col `div` max 1 width)
          at = if k == 0 then LineRow line else WrapRow line k
       in (\row -> (row, min (width - 1) (col - k * width))) <$> lookup at (zip rows [0 ..])
  | otherwise = (,col - viewLeft (edView ed)) <$> rowOfLine rows line
  where
    line = posLine (rangeHead (primary (docSelection (edDoc ed))))
    col = cursorDisplayCol ed
    -- The rows on screen (a review's extra rows included, ADR change-review).
    rows = screenRows ed width top height

-- | The rows a text area of a width and height shows from a top line: a
-- review's extra rows (ADR change-review), and with soft wrap, as many
-- rows for each line as it needs.
screenRows :: Editor -> Int -> Int -> Int -> [DisplayRow]
screenRows ed width top height =
  displayRowsWrapped
    (reviewFor ed (docId (edDoc ed)))
    (if optSoftWrap (edOptions ed) then segmentsOf ed width else const 1)
    (lineCount (docBuffer (edDoc ed)))
    top
    height

-- | How many rows of a width a line takes when wrapped.
segmentsOf :: Editor -> Int -> Int -> Int
segmentsOf ed width line =
  let text = lineAt line (docBuffer (edDoc ed))
      w = displayCol (optTabWidth (edOptions ed)) text (T.length text)
   in max 1 ((w + max 1 width - 1) `div` max 1 width)

-- | Scroll the view so the primary cursor is on screen.
ensureCursorVisible :: Editor -> Editor
ensureCursorVisible ed = ed {edView = extraRows (unwrapped (scrollToCursor (height, width) scrolloff cursor (edView ed)))}
  where
    (height, width) = focusedTextSize ed
    -- A terminal's screen ends at the window's bottom (ADR terminal).
    scrolloff = case docKind (edDoc ed) of
      TermDoc _ -> 0
      _ -> optScrolloff (edOptions ed)
    wrapping = optSoftWrap (edOptions ed)
    line = posLine (rangeHead (primary (docSelection (edDoc ed))))
    cursor = (line, if wrapping then 0 else cursorDisplayCol ed)
    -- Wrapped lines never scroll sideways.
    unwrapped v = if wrapping then v {viewLeft = 0} else v
    -- A review's extra rows (ADR change-review) and wrapped lines' rows take
    -- screen rows too: scroll further until the cursor is drawn above the
    -- margin.
    extraRows v
      | wrapping || isJust (reviewFor ed (docId (edDoc ed))) = go (height + 100) v
      | otherwise = v
    go :: Int -> View -> View
    go 0 view = view
    go n view =
      case cursorRow ed {edView = view} width (viewTop view) height of
        Just (row, _) | row < max 1 (height - scrolloff) || viewTop view >= line -> view
        _ -> go (n - 1) view {viewTop = viewTop view + 1}
