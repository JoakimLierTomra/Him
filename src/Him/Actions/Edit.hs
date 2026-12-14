-- | Actions that change modes or text.
module Him.Actions.Edit
  ( actions
  , exCommands
  , insertChar
  , newLine
  ) where

import Control.Applicative ((<|>))
import Control.Monad.Trans.State.Strict (gets, modify')
import Data.Char (isUpper, toLower, toUpper)
import Data.Text qualified as T
import Him.Action
import Him.Buffer (nextPos)
import Him.Buffer qualified as Buffer
import Him.Position (Pos (..))
import Him.EditorM
import Him.Effect (Effect (..))
import Him.Document (Document (..))
import Him.Comment (toggleBlockComments, toggleLineComments)
import Him.Edit
import Him.Indent (indentLines, indentUnit, unindentLines)
import Him.Language (Language (..), detectLanguage, languages)
import Him.Actions.Register (selectedRegister, yank)
import Him.Actions.SyntaxTree (newLineIndent, treeForIndent)
import Control.Monad.IO.Class (liftIO)
import Him.History (History, Snapshot (..), redo, undo)
import Him.Editor (Await (..), Editor (..))
import Him.Mode (Mode (..))
import Him.Key (parseKeys)
import Him.Ex (ExArgs (..), ExCommand (..))
import Him.Options (Options (..))
import Text.Read (readMaybe)
import Him.Selection

actions :: [Action]
actions =
  [ simple "normal_mode" GModes "Return to normal mode" (setMode Normal)
  , simple "insert_mode" GModes "Insert before the selection" $ do
      modifySelection (\_ r -> point (rangeStart r))
      setMode Insert
  , simple "append_mode" GModes "Insert after the selection" $ do
      modifySelection (\d r -> point (nextPos (docBuffer d) (rangeEnd r)))
      setMode Insert
  , simple "insert_at_line_start" GModes "Insert at the start of the line (after its indentation)" $ do
      modifySelection $ \d r ->
        let l = posLine (rangeHead r)
         in point (Pos l (T.length (T.takeWhile (\c -> c == ' ' || c == '\t') (Buffer.lineAt l (docBuffer d)))))
      setMode Insert
  , simple "insert_at_line_end" GModes "Insert at the end of the line" $ do
      modifySelection (\d r -> let l = posLine (rangeHead r) in point (Pos l (Buffer.lineLength l (docBuffer d))))
      setMode Insert
  , simple "open_below" GEditing "Open a new line below and insert (indented as the syntax says, else as the line)" $ do
      openIndented Below
      setMode Insert
  , simple "open_above" GEditing "Open a new line above and insert (indented as the syntax says, else as the line)" $ do
      openIndented Above
      setMode Insert
  , simple "replace" GEditing "Replace each selected character with the next key" $
      modify' (\e -> e {edAwait = Just AwaitReplaceChar})
  , simple "to_lower" GEditing "Make the selected text lower case" (edit (mapChars toLower))
  , simple "to_upper" GEditing "Make the selected text upper case" (edit (mapChars toUpper))
  , simple "swap_case" GEditing "Swap the case of the selected text (upper to lower, lower to upper)" $
      edit (mapChars (\c -> if isUpper c then toLower c else toUpper c))
  , simple "toggle_comments" GEditing "Comment or uncomment the selected lines (a block comment where the language has no line comments)" $
      comments (\l -> (toggleLineComments <$> langLineComment l) <|> (toggleBlockComments <$> langBlockComment l))
  , simple "toggle_line_comments" GEditing "Comment or uncomment the selected lines with line comments" $
      comments (fmap toggleLineComments . langLineComment)
  , simple "toggle_block_comments" GEditing "Wrap each selection in a block comment, or unwrap it" $
      comments (fmap toggleBlockComments . langBlockComment)
  , simple "join_selections" GEditing "Join the selected lines (or the next line to this one) with single spaces" $
      editSelection (joinLines False)
  , simple "join_selections_space" GEditing "Join lines like join_selections, and select the spaces put between them" $
      editSelection (joinLines True)
  , simple "select_mode" GModes "Toggle select (extend) mode" $
      gets edMode >>= \m -> setMode (if m == Select then Normal else Select)
  , simple "insert_newline" GEditing "Insert a line break, indented as the syntax says (else as the line)" newLine
  , simple "insert_tab" GEditing "Insert one level of indentation: the file's (a tab, or spaces), else as tab-width and expand-tab say" $
      edit . insertAtHead . indentUnit =<< docIndentation
  , action "indent" GEditing "Indent the selected lines by one level (or <count>)" (optional "1" 1 (int "count")) $ \n ->
      docIndentation >>= \ind -> editSelection (indentLines ind n)
  , action "unindent" GEditing "Take one level (or <count>) of indentation off the selected lines" (optional "1" 1 (int "count")) $ \n ->
      docIndentation >>= \ind -> editSelection (unindentLines ind n)
  , simple "delete_char_backward" GEditing "Delete the character before the cursor (both of an empty pair, with auto-pairs)" $
      autoPairsOn >>= \on -> edit (if on then deletePairBackward else deleteBackward)
  , simple "delete_word_backward" GEditing "Delete the word before the cursor (C-w in insert mode)" (edit deleteWordBackward)
  , simple "delete_to_line_start" GEditing "Delete back to the line's indentation, or its start (C-u in insert mode)" (edit deleteToLineStart)
  , action "increment" GEditing "Add <count> (or 1) to the number under or after the cursor" count $ \n -> edit (incrementNumber (toInteger n))
  , action "decrement" GEditing "Subtract <count> (or 1) from the number under or after the cursor" count $ \n -> edit (incrementNumber (negate (toInteger n)))
  , simple "align_selections" GEditing "Align the selections in columns with spaces (the first of each line in one column, the second in the next…)" $ do
      tabWidth <- gets (optTabWidth . edOptions)
      d <- getDoc
      case alignSelections tabWidth (docBuffer d) (docSelection d) of
        Left e -> failWith e
        Right _ -> editSelection (\b sel -> either (const (b, sel)) id (alignSelections tabWidth b sel))
  , action "reflow" GEditing "Rewrap the selected lines to a width (default: the text-width setting)" (optional "text-width" 0 (int "width")) reflow
  , simple "delete_char_forward" GEditing "Delete the character under the cursor" (edit deleteForward)
  , simple "delete_selection" GEditing "Delete the selection (and yank it)" $ do
      yank =<< selectedRegister
      edit deleteSelection
      setMode Normal
  , simple "change_selection" GEditing "Delete the selection (and yank it), then insert" $ do
      yank =<< selectedRegister
      edit deleteSelection
      setMode Insert
  , simple "undo" GHistory "Undo the last change" (history "nothing to undo" undo)
  , simple "redo" GHistory "Redo the last undone change" (history "nothing to redo" redo)
  , action "insert_text" GEditing "Insert text before the selection" (text "text") (edit . insertAtHead)
  , action "set_mode" GModes "Switch to a mode" (choice "mode" [("normal", Normal), ("insert", Insert), ("select", Select)]) setMode
  , action "sticky_prefix" GMisc "Open a key prefix's menu and keep it open after each key (esc or an unbound key closes it)" (text "keys") stickyPrefix
  , simple "no_op" GMisc "Do nothing (bind a key to this to disable it)" (pure ())
  , simple "suspend" GMisc "Suspend the editor (fg in the shell brings it back; him-gui minimizes its window)" (request Suspend)
  , action "font_size_increase" GMisc "Make him-gui's font <count> (or 1) pixels bigger" count (fontSize . (+))
  , action "font_size_decrease" GMisc "Make him-gui's font <count> (or 1) pixels smaller" count (fontSize . subtract)
  , simple "font_size_reset" GMisc "Set him-gui's font size back to the config file's" (request ResetFontSize)
  ]

-- | Change @gui.font-size@ for this session (him-gui follows it).
fontSize :: (Int -> Int) -> EditorM ()
fontSize change = do
  o <- gets edOptions
  let px = max 4 (min 200 (change (optGuiFontSize o)))
  modify' (\e -> e {edOptions = o {optGuiFontSize = px}})
  info ("gui.font-size = " <> T.pack (show px))

exCommands :: [ExCommand]
exCommands =
  [ ExCommand ["reflow"] "Rewrap the selected lines to a width: :reflow 72 (without one, the text-width setting)" NoArgs $ \case
      [] -> reflow 0
      [w] | Just n <- readMaybe (T.unpack w), n > 0 -> reflow n
      _ -> failWith "usage: :reflow [width]"
  ]

-- | Rewrap to a width; 0 means the @text-width@ setting. Comment prefixes
-- are those of the document's language.
reflow :: Int -> EditorM ()
reflow n = do
  width <- if n > 0 then pure n else gets (optTextWidth . edOptions)
  d <- getDoc
  let lang = docPath d >>= \p -> detectLanguage languages p (Buffer.lineAt 0 (docBuffer d))
  editSelection (reflowLines (lang >>= langLineComment) width)

count :: ArgSpec Int
count = max 1 <$> optional "1" 1 (int "count")

autoPairsOn :: EditorM Bool
autoPairsOn = gets (optAutoPairs . edOptions)

-- | Undo or redo: swap the current state with one from the history.
history :: T.Text -> (Snapshot -> History -> Maybe (Snapshot, History)) -> EditorM ()
history nothingMsg step = do
  notRepeatable
  d <- getDoc
  case step (Snapshot (docBuffer d) (docSelection d)) (docHistory d) of
    Nothing -> info nothingMsg
    -- In a REPL or chat buffer, undo may change the input only (output
    -- that came since is not undone away, ADR transcripts).
    Just (Snapshot buf _, _) | not (transcriptKept d buf) -> failWith transcriptMessage
    Just (Snapshot buf sel, h) ->
      modifyDoc $ \doc ->
        doc
          { docBuffer = buf
          , docSelection = sel
          , docHistory = h
          , docDirty = buf /= docSavedBuffer doc
          , docVersion = docVersion doc + 1
          }

-- | Toggle comments the way the document's language writes them.
comments :: (Language -> Maybe (Buffer.Buffer -> Selection -> (Buffer.Buffer, Selection))) -> EditorM ()
comments toggle = do
  d <- getDoc
  case docPath d >>= \p -> detectLanguage languages p (Buffer.lineAt 0 (docBuffer d)) of
    Nothing -> failWith "no language known for this buffer, so no comment syntax"
    Just l -> maybe (failWith ("no such comments in " <> langName l)) editSelection (toggle l)

-- | The indentation the syntax tree gives a new line started at each
-- range's position (ADR syntax-tree); 'Nothing' for a range without a
-- position or when there is no tree or indent query.
syntaxIndents :: (Buffer.Buffer -> Range -> Maybe Pos) -> EditorM [Maybe T.Text]
syntaxIndents at = do
  d <- getDoc
  ind <- docIndentation
  tree <- treeForIndent
  let b = docBuffer d
  liftIO $ traverse (\r -> maybe (pure Nothing) (\(t, p) -> newLineIndent t ind b p) ((,) <$> tree <*> at b r)) (ranges (docSelection d))

-- | @ret@ in insert mode.
newLine :: EditorM ()
newLine = do
  indents <- syntaxIndents (\_ r -> Just (rangeHead r))
  pairs <- autoPairsOn
  unit <- indentUnit <$> docIndentation
  editEach (\i -> insertNewlineWith (if pairs then Just unit else Nothing) (indents !! i))

-- | @o@ / @O@.
openIndented :: LineDirection -> EditorM ()
openIndented dir = do
  indents <- syntaxIndents (openLineAt dir)
  editEach (\i -> openLineWith dir (indents !! i))

insertChar :: Char -> EditorM ()
insertChar c = autoPairsOn >>= \on -> edit (if on then insertPaired c else insertAtHead (T.singleton c))

modifySelection :: (Document -> Range -> Range) -> EditorM ()
modifySelection f = modifyDoc (\d -> d {docSelection = mapRanges (f d) (docSelection d)})

-- | @sticky_prefix z@: as if @z@ was typed, and the keymap returns to it after
-- each command that follows ("Him.Session").
stickyPrefix :: T.Text -> EditorM ()
stickyPrefix t = case parseKeys t of
  Just keys@(_ : _) -> modify' (\e -> e {edPending = keys, edSticky = Just keys})
  _ -> failWith ("sticky_prefix: not keys: " <> t)
