-- | Editing features through the real config: bracketed paste.
module Test.Editing
  ( pasteTests
  ) where

import Control.Monad.Trans.State.Strict (execStateT)
import Data.Foldable (foldlM)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Him.App (handleEvent)
import Him.Buffer qualified as B
import Him.Config.Default (defaultConfig)
import Him.Document
import Him.Editor
import Him.Event (Event (..))
import Him.Key
import Him.Mode (Mode (..))
import Him.Position (Pos (..))
import Him.Selection
import Test.Harness
import Test.Util

-- | A paste is inserted as it is: no auto-pairs, no auto-indent.
pasteTests :: IO [Test]
pasteTests = do
  config <- either (fail . show) pure defaultConfig
  let start t = newEditor (24, 80) (newDocument Nothing (buf t))
      typeKeys ks ed = foldlM (\e k -> execStateT (handleEvent config (EvKey k)) e) ed (fromMaybe (error ("bad keys: " <> show ks)) (parseKeys ks))
      pasted t = execStateT (handleEvent config (EvPaste t))
      textOf = B.toText . docBuffer . edDoc
      selOf e = let r = primary (docSelection (edDoc e)) in (rangeAnchor r, rangeHead r)
  insert <- typeKeys "esc" =<< pasted "f(x) {\n  y\n}" =<< typeKeys "i" (start "  z")
  normal <- pasted "ab" (start "xy")
  cmdline <- pasted "w\nq" =<< typeKeys ":" (start "")
  undone <- typeKeys "u" =<< typeKeys "esc" =<< pasted "one\ntwo" =<< typeKeys "i" (start "x")
  pure
    [ test "insert mode: the text as it is, before the cursor" (assertEqual ("f(x) {\n  y\n}  z" :: Text) (textOf insert))
    , test "insert mode: the cursor after it" (assertEqual (Pos 2 1) (snd (selOf insert)))
    , test "normal mode: before the selection, and selected" (assertEqual ("abxy", (Pos 0 0, Pos 0 1)) (textOf normal, selOf normal))
    , test "the : line: one line" (assertEqual ("w q", CmdLine) (edCmdLine cmdline, edMode cmdline))
    , test "undone with the insert" (assertEqual "x" (textOf undone))
    ]
