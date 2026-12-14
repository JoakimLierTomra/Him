-- | Search actions: @/@ and @?@ prompts with an incremental preview, @n@ and
-- @N@ to repeat, @*@ (or @'@) to search for the selection.
module Him.Actions.Search
  ( actions
  , exCommands
  , startSearch
  , executeSearch
  , executeSelect
  , cancelSearch
  , refreshSearchPreview
  , searchSelection
  ) where

import Control.Monad.Trans.State.Strict (gets, modify')
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Him.Action
import Him.EditorM
import Him.Actions.Jump (jumping)
import Him.Document (Document (..))
import Him.Edit (selectionText)
import Him.Editor
import Him.Options (Options (..))
import Him.Mode (Mode (..))
import Him.Buffer (Buffer)
import Him.Ex (ExArgs (..), ExCommand (..))
import Him.Regex (escapeRegex)
import Him.Search
import Him.Selection

actions :: [Action]
actions =
  [ simple "search_forward" GSearch "Search forward (/)" (startSearch Forward)
  , simple "search_backward" GSearch "Search backward (?)" (startSearch Backward)
  , simple "search_next" GSearch "Select the next match of the last search" (repeatSearch Forward)
  , simple "search_prev" GSearch "Select the previous match of the last search" (repeatSearch Backward)
  , simple "search_selection" GSearch "Use the selection as the search pattern" $
      searchSelection >>= mapM_ (\t -> info ("search: " <> t))
  , simple "select_matches" GSelection "Select the matches of a pattern (a regex) inside the selection (s)" (startSelect SelectInside)
  , simple "split_selection" GSelection "Split the selection on the matches of a pattern (S)" (startSelect SplitOn)
  , simple "keep_selections" GSelection "Keep the ranges that match a pattern (K; a leading ! keeps those that don't)" (startSelect (KeepWith True))
  , simple "remove_selections" GSelection "Remove the ranges that match a pattern (D; a leading ! removes those that don't)" (startSelect (KeepWith False))
  , simple "clear_search_highlight" GSearch "Stop highlighting the matches of the last search (:noh)" clearSearchHighlight
  , action "search_text" GSearch "Search forward for the given text" (text "pattern") $ \pattern -> do
      setSearchRegister pattern
      repeatSearch Forward
  ]

exCommands :: [ExCommand]
exCommands =
  [ ExCommand ["nohlsearch", "noh"] "Stop highlighting the matches of the last search" NoArgs (const clearSearchHighlight)
  ]

startSelect :: SelectKind -> EditorM ()
startSelect kind = do
  sel <- docSelection <$> getDoc
  modify' (startPrompt (SelectPrompt kind sel) "")
  setMode CmdLine

clearSearchHighlight :: EditorM ()
clearSearchHighlight = modify' (\e -> e {edSearchHighlight = False})

showSearchHighlight :: EditorM ()
showSearchHighlight = modify' (\e -> e {edSearchHighlight = True})

-- | Compile what was typed for the options' case rule.
patternFor :: Text -> EditorM (Either Text Needle)
patternFor t = gets (\e -> compilePattern (optSmartCase (edOptions e)) t)

searchRegister :: Char
searchRegister = '/'

setSearchRegister :: Text -> EditorM ()
setSearchRegister t = setRegister searchRegister [t]

-- | Make the primary selection the search pattern (for @n@ / @N@), escaped
-- so it matches literally, and return it; a selection spanning lines is
-- refused.
searchSelection :: EditorM (Maybe Text)
searchSelection = do
  d <- getDoc
  let t = selectionText (docBuffer d) (primary (docSelection d))
  if T.any (== '\n') t
    then Nothing <$ failWith "cannot search for text spanning lines"
    else Just t <$ (setSearchRegister (escapeRegex t) >> showSearchHighlight)

lastSearch :: EditorM (Maybe Text)
lastSearch = listToMaybe <$> getRegister searchRegister

startSearch :: Direction -> EditorM ()
startSearch dir = do
  sel <- docSelection <$> getDoc
  modify' (startPrompt (SearchPrompt dir sel) "")
  setMode CmdLine

-- | Enter on the search prompt. An empty pattern repeats the last search.
executeSearch :: Direction -> Selection -> Text -> EditorM ()
executeSearch dir origin typed = do
  pattern <-
    if T.null typed
      then fromMaybe "" <$> lastSearch
      else pure typed
  modify' (\e -> e {edPreviewPending = False})
  setSelection origin
  patternFor pattern >>= \case
    Left err -> failWith err
    Right needle -> do
      setSearchRegister pattern
      showSearchHighlight
      jumping (jump dir needle origin)

-- | Enter on the @s@ / @S@ / @K@ / @D@ prompt.
executeSelect :: SelectKind -> Selection -> Text -> EditorM ()
executeSelect kind origin typed = do
  modify' (\e -> e {edPreviewPending = False})
  setSelection origin
  d <- getDoc
  let (kind', pattern) = negated kind typed
  patternFor pattern >>= \case
    Left err -> failWith err
    Right needle -> case reshape kind' needle (docBuffer d) origin of
      Nothing -> failWith ((if kind == SelectInside then "no matches: " else "no selections left: ") <> typed)
      Just sel -> setSelection sel

-- | @K !pattern@ removes, @D !pattern@ keeps.
negated :: SelectKind -> Text -> (SelectKind, Text)
negated (KeepWith keep) t
  | Just rest <- T.stripPrefix "!" t = (KeepWith (not keep), rest)
negated kind t = (kind, t)

reshape :: SelectKind -> Needle -> Buffer -> Selection -> Maybe Selection
reshape = \case
  SelectInside -> selectMatches
  SplitOn -> splitMatches
  KeepWith keep -> keepMatching keep

cancelSearch :: Selection -> EditorM ()
cancelSearch origin = do
  modify' (\e -> e {edPreviewPending = False})
  setSelection origin

repeatSearch :: Direction -> EditorM ()
repeatSearch dir =
  lastSearch >>= \case
    Nothing -> failWith "no previous search (use / first)"
    Just pattern -> patternFor pattern >>= \case
      Left err -> failWith err
      Right needle -> do
        showSearchHighlight
        getDoc >>= jumping . jump dir needle . docSelection

-- | Select the next match in a direction, searching from a selection.
jump :: Direction -> Needle -> Selection -> EditorM ()
jump dir needle sel = do
  d <- getDoc
  mode <- gets edMode
  wrap <- gets (optWrapAround . edOptions)
  case findMatch wrap dir needle (docBuffer d) (rangeStart (primary sel)) of
    Nothing -> failWith ("pattern not found: " <> needleText needle)
    Just m -> do
      setSelection (selectMatch mode m sel)
      if matchWrapped m then info "search wrapped around" else pure ()

-- | The match becomes the primary range (in select mode it extends it).
selectMatch :: Mode -> Match -> Selection -> Selection
selectMatch mode m = modifyPrimary $ \r ->
  Range (if mode == Select then rangeAnchor r else matchStart m) (matchEnd m) Nothing

setSelection :: Selection -> EditorM ()
setSelection sel = modifyDoc (\d -> d {docSelection = sel})

-- | Incremental search: show the first match of the text typed so far,
-- searching from where the search started. Called once before rendering,
-- so a burst of typed keys searches once.
refreshSearchPreview :: Editor -> Editor
refreshSearchPreview ed = case (edPreviewPending ed, edMode ed, edPrompt ed) of
  (True, CmdLine, SearchPrompt dir origin) -> preview origin $ \needle buf -> do
    m <- findMatch (optWrapAround (edOptions ed)) dir needle buf (rangeStart (primary origin))
    pure (selectMatch Normal m origin)
  (True, CmdLine, SelectPrompt kind origin) ->
    let (kind', pattern) = negated kind (edCmdLine ed)
     in previewWith pattern origin $ \needle buf -> reshape kind' needle buf origin
  _ -> ed {edPreviewPending = False}
  where
    preview = previewWith (edCmdLine ed)
    previewWith pattern origin f =
      let doc = edDoc ed
          shown = either (const Nothing) Just (compilePattern (optSmartCase (edOptions ed)) pattern) >>= \needle -> f needle (docBuffer doc)
       in ed
            { edPreviewPending = False
            , edDoc = doc {docSelection = fromMaybe origin shown}
            }
