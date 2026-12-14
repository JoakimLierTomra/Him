-- | The editor's settings (the @[editor]@ section of the config file,
-- ADR settings-table), and one table describing them: each setting's key, doc, type
-- and how it is read, so checking, applying and @--dump-default-config@
-- cannot drift apart.
module Him.Options
  ( Options (..)
  , defaultOptions
  , LineNumbers (..)
  , CursorKind (..)
  , cursorKindFor
  , OptionSpec (..)
  , optionSpecs
  , setOption
  , optionSections
  ) where

import Data.List (find)
import Data.Text (Text)
import Data.Text qualified as T
import Him.Clipboard (ClipboardProvider (..), systemProviders)
import Him.Json (Value (..))
import Him.Mode (Mode (..))

data LineNumbers = LineNumbersAbsolute | LineNumbersRelative | LineNumbersOff
  deriving stock (Eq, Show)

-- | A cursor's shape; the terminal frontend maps it to its escape codes.
data CursorKind = CursorKindBlock | CursorKindBar | CursorKindUnderline
  deriving stock (Eq, Show)

data Options = Options
  { optScrolloff :: !Int
  , optShowHidden :: !Bool
  -- ^ Dotfiles in directory listings (@g .@ toggles it).
  , optTabWidth :: !Int
  , optExpandTab :: !Bool
  -- ^ @tab@ in insert mode inserts spaces up to the next tab stop.
  , optLineNumbers :: !LineNumbers
  , optCursorLine :: !Bool
  -- ^ The lines with a cursor are highlighted (@ui.cursorline@).
  , optRulers :: ![Int]
  -- ^ Columns (from 1) marked down the text area (@ui.virtual.ruler@).
  , optCursorNormal :: !CursorKind
  , optCursorInsert :: !CursorKind
  , optCursorSelect :: !CursorKind
  , optCursorCommand :: !CursorKind
  -- ^ On the @:@ line and in pickers.
  , optAutoCompletion :: !Bool
  , optCompletionTriggerLen :: !Int
  , optAutoSignatureHelp :: !Bool
  , optHoverLines :: !Int
  , optSmartCase :: !Bool
  , optWrapAround :: !Bool
  , optSearchHighlight :: !Bool
  -- ^ Highlight every match of the last search.
  , optSoftWrap :: !Bool
  -- ^ Lines wider than the text area continue on the next rows.
  , optAutoPairs :: !Bool
  -- ^ Typing an opening bracket or quote inserts its closer too.
  , optAutoReload :: !Bool
  -- ^ A buffer without unsaved changes follows its file when something
  -- else changes it.
  , optTextWidth :: !Int
  -- ^ The width @:reflow@ wraps to without a number.
  , optPickerHidden :: !Bool
  , optPickerGitIgnore :: !Bool
  , optPickerIgnore :: !Bool
  , optPickerFollowSymlinks :: !Bool
  , optPickerMaxFiles :: !Int
  , optPreview :: !Bool
  , optPreviewMinWidth :: !Int
  , optPreviewMaxSize :: !Int
  -- ^ In bytes; larger files are not read for the preview.
  , optEscapeTimeout :: !Int
  -- ^ Milliseconds to wait after @esc@ for the rest of an escape sequence.
  , optClipboardProvider :: !Text
  -- ^ The provider of the @+@ and @*@ registers ("Him.Clipboard"), or @auto@.
  , optGuiFont :: !Text
  -- ^ The font of a GUI front end (a fontconfig pattern), read at startup.
  , optGuiFontSize :: !Int
  -- ^ Its size in pixels.
  }
  deriving stock (Eq, Show)

defaultOptions :: Options
defaultOptions =
  Options
    { optScrolloff = 3
    , optShowHidden = False
    , optTabWidth = 4
    , optExpandTab = False
    , optLineNumbers = LineNumbersAbsolute
    , optCursorLine = False
    , optRulers = []
    , optCursorNormal = CursorKindBlock
    , optCursorInsert = CursorKindBar
    , optCursorSelect = CursorKindBlock
    , optCursorCommand = CursorKindBar
    , optAutoCompletion = True
    , optCompletionTriggerLen = 2
    , optAutoSignatureHelp = True
    , optHoverLines = 30
    , optSmartCase = True
    , optWrapAround = True
    , optSearchHighlight = True
    , optSoftWrap = False
    , optAutoPairs = True
    , optAutoReload = True
    , optTextWidth = 80
    , optPickerHidden = False
    , optPickerGitIgnore = True
    , optPickerIgnore = True
    , optPickerFollowSymlinks = True
    , optPickerMaxFiles = 500000
    , optPreview = True
    , optPreviewMinWidth = 60
    , optPreviewMaxSize = 20 * 1024 * 1024
    , optEscapeTimeout = 30
    , optClipboardProvider = "auto"
    , optGuiFont = "monospace"
    , optGuiFontSize = 16
    }

-- | The cursor shape in a mode.
cursorKindFor :: Options -> Mode -> CursorKind
cursorKindFor o = \case
  Normal -> optCursorNormal o
  Directory -> optCursorNormal o
  Insert -> optCursorInsert o
  Completing -> optCursorInsert o
  Repl -> optCursorInsert o
  Chat -> optCursorInsert o
  Terminal -> optCursorInsert o
  TerminalNormal -> optCursorNormal o
  Select -> optCursorSelect o
  CmdLine -> optCursorCommand o
  Picking -> optCursorCommand o

-- | One setting: its key below @[editor]@ (@"tab-width"@, or
-- @"search.smart-case"@ for a sub-table), what it does, how to read a
-- value, and its value in some options (as TOML, for the dump).
data OptionSpec = OptionSpec
  { osKey :: !Text
  , osDoc :: !Text
  , osSet :: Value -> Options -> Either Text Options
  , osShow :: Options -> Text
  , osValues :: ![Value]
  -- ^ The values it takes, when they are few (a flag's, a choice's), for
  -- completion and @:toggle@.
  }

-- | The sub-tables, in the order the dump writes them (@""@ is @[editor]@
-- itself).
optionSections :: [Text]
optionSections = ["", "cursor-shape", "lsp", "search", "file-picker", "picker", "gui"]

optionSpecs :: [OptionSpec]
optionSpecs =
  [ int "scrolloff" "lines kept visible above and below the cursor" 0 optScrolloff (\v o -> o {optScrolloff = v})
  , bool "show-hidden-files" "dotfiles in directory listings (g . toggles)" optShowHidden (\v o -> o {optShowHidden = v})
  , int "tab-width" "columns between tab stops, and one level of indentation where the file, its .editorconfig or its language do not say" 1 optTabWidth (\v o -> o {optTabWidth = v})
  , bool "expand-tab" "indent with spaces instead of tabs, where the file, its .editorconfig or its language do not say" optExpandTab (\v o -> o {optExpandTab = v})
  , choice "line-number" "absolute, relative or off" [("absolute", LineNumbersAbsolute), ("relative", LineNumbersRelative), ("off", LineNumbersOff)] optLineNumbers (\v o -> o {optLineNumbers = v})
  , bool "cursorline" "highlight the lines with a cursor" optCursorLine (\v o -> o {optCursorLine = v})
  , OptionSpec "rulers" "columns to mark down the text area, from 1 (e.g. [80, 120])" (\v o -> case v of
      JArray vs | Just cols <- traverse column vs -> Right o {optRulers = cols}
      _ -> Left "editor.rulers must be a list of columns, e.g. [80, 120]") (\o -> "[" <> T.intercalate ", " (map (T.pack . show) (optRulers o)) <> "]") []
  , choice "clipboard-provider" "the clipboard of the + and * registers: auto (the first that works here), or one of these" [(n, n) | n <- "auto" : map cbName systemProviders] optClipboardProvider (\v o -> o {optClipboardProvider = v})
  , int "escape-timeout" "milliseconds to wait after esc for a key sequence (read at startup)" 0 optEscapeTimeout (\v o -> o {optEscapeTimeout = v})
  , cursor "normal" optCursorNormal (\v o -> o {optCursorNormal = v})
  , cursor "insert" optCursorInsert (\v o -> o {optCursorInsert = v})
  , cursor "select" optCursorSelect (\v o -> o {optCursorSelect = v})
  , cursor "command" optCursorCommand (\v o -> o {optCursorCommand = v})
  , bool "lsp.auto-completion" "the completion menu opens while typing (C-x opens it anyway)" optAutoCompletion (\v o -> o {optAutoCompletion = v})
  , int "lsp.completion-trigger-len" "characters of a word typed before completion opens" 1 optCompletionTriggerLen (\v o -> o {optCompletionTriggerLen = v})
  , bool "lsp.auto-signature-help" "signature help after ( and ," optAutoSignatureHelp (\v o -> o {optAutoSignatureHelp = v})
  , int "lsp.hover-lines" "most lines a hover shows" 1 optHoverLines (\v o -> o {optHoverLines = v})
  , bool "search.smart-case" "ignore case unless the pattern has an upper-case letter" optSmartCase (\v o -> o {optSmartCase = v})
  , bool "search.wrap-around" "searches continue from the other end of the file" optWrapAround (\v o -> o {optWrapAround = v})
  , bool "search.highlight" "highlight every match of the last search (esc or :noh hides them)" optSearchHighlight (\v o -> o {optSearchHighlight = v})
  , bool "soft-wrap" "show long lines on several rows instead of scrolling sideways" optSoftWrap (\v o -> o {optSoftWrap = v})
  , bool "auto-pairs" "typing ( [ { \" ' inserts the closer too" optAutoPairs (\v o -> o {optAutoPairs = v})
  , bool "auto-reload" "load a file again when something else changes it on disk (buffers without unsaved changes)" optAutoReload (\v o -> o {optAutoReload = v})
  , int "text-width" "the width :reflow wraps to without a number" 1 optTextWidth (\v o -> o {optTextWidth = v})
  , bool "file-picker.hidden" "list hidden files (dotfiles) too" optPickerHidden (\v o -> o {optPickerHidden = v})
  , bool "file-picker.git-ignore" "skip what .gitignore and .git/info/exclude ignore" optPickerGitIgnore (\v o -> o {optPickerGitIgnore = v})
  , bool "file-picker.ignore" "skip what .ignore files ignore" optPickerIgnore (\v o -> o {optPickerIgnore = v})
  , bool "file-picker.follow-symlinks" "enter linked directories" optPickerFollowSymlinks (\v o -> o {optPickerFollowSymlinks = v})
  , int "file-picker.max-files" "stop listing after this many files" 1 optPickerMaxFiles (\v o -> o {optPickerMaxFiles = v})
  , bool "picker.preview" "show the file beside the list" optPreview (\v o -> o {optPreview = v})
  , int "picker.preview-min-width" "narrowest picker that still shows the preview" 0 optPreviewMinWidth (\v o -> o {optPreviewMinWidth = v})
  , int "picker.preview-max-size" "bytes; larger files are not previewed" 0 optPreviewMaxSize (\v o -> o {optPreviewMaxSize = v})
  , text "gui.font" "the font of him-gui, as a fontconfig pattern (e.g. \"DejaVu Sans Mono\"; read at startup)" optGuiFont (\v o -> o {optGuiFont = v})
  , int "gui.font-size" "the font size of him-gui in pixels (read at startup)" 4 optGuiFontSize (\v o -> o {optGuiFontSize = v})
  ]
  where
    int :: Text -> Text -> Int -> (Options -> Int) -> (Int -> Options -> Options) -> OptionSpec
    int key doc low get set =
      OptionSpec key (doc <> " (a number, at least " <> T.pack (show low) <> ")") (\v o -> case v of
        JInt n | n >= toInteger low, n <= toInteger (maxBound :: Int) -> Right (set (fromInteger n) o)
        _ -> Left ("editor." <> key <> " must be a whole number, at least " <> T.pack (show low))) (T.pack . show . get) []
    text :: Text -> Text -> (Options -> Text) -> (Text -> Options -> Options) -> OptionSpec
    text key doc get set =
      OptionSpec key doc (\v o -> case v of
        JString t | not (T.null t) -> Right (set t o)
        _ -> Left ("editor." <> key <> " must be a non-empty string")) (quote . get) []
    bool :: Text -> Text -> (Options -> Bool) -> (Bool -> Options -> Options) -> OptionSpec
    bool key doc get set =
      OptionSpec key doc (\v o -> case v of
        JBool b -> Right (set b o)
        _ -> Left ("editor." <> key <> " must be true or false")) (\o -> if get o then "true" else "false") [JBool False, JBool True]
    choice :: Eq a => Text -> Text -> [(Text, a)] -> (Options -> a) -> (a -> Options -> Options) -> OptionSpec
    choice key doc names get set =
      OptionSpec key doc (\v o -> case v of
        JString t | Just x <- lookup t names -> Right (set x o)
        _ -> Left ("editor." <> key <> " must be one of " <> T.intercalate ", " (map (quote . fst) names))) (\o -> maybe "?" (quote . fst) (find ((== get o) . snd) names)) [JString n | (n, _) <- names]
    cursor mode = choice ("cursor-shape." <> mode) ("in " <> mode <> " mode: block, bar or underline" <> if mode == "command" then " (also pickers)" else "") [("block", CursorKindBlock), ("bar", CursorKindBar), ("underline", CursorKindUnderline)]
    quote t = "\"" <> t <> "\""
    column = \case
      JInt n | n >= 1, n <= 100000 -> Just (fromInteger n)
      _ -> Nothing

-- | Set one setting by its key; an unknown key is an error that lists
-- the known ones of its table.
setOption :: Text -> Value -> Options -> Either Text Options
setOption key v o = case find ((== key) . osKey) optionSpecs of
  Just spec -> osSet spec v o
  Nothing ->
    let (section, _) = T.breakOnEnd "." key
        known = [T.drop (T.length section) (osKey s) | s <- optionSpecs, section `T.isPrefixOf` osKey s, not (T.any (== '.') (T.drop (T.length section) (osKey s)))]
        table = if T.null section then "editor" else "editor." <> T.dropEnd 1 section
     in Left ("unknown setting editor." <> key <> " (known in [" <> table <> "]: " <> T.intercalate ", " known <> ")")
