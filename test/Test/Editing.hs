-- | Editing features through the real config: bracketed paste, files
-- changed on disk.
module Test.Editing
  ( pasteTests
  , fileWatchTests
  , alignTests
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
import Him.File (loadDocument)
import Data.Text.IO qualified as TIO
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory, removeDirectoryRecursive)
import Data.Text qualified as T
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

-- | A file changed by something else: an unmodified buffer follows it; a
-- modified one is not overwritten without @!@.
fileWatchTests :: IO [Test]
fileWatchTests = do
  config <- either (fail . show) pure defaultConfig
  tmp <- getTemporaryDirectory
  let dir = tmp <> "/him-test-watch"
      path = dir <> "/a.txt"
      typeKeys ks ed = foldlM (\e k -> execStateT (handleEvent config (EvKey k)) e) ed (fromMaybe (error ("bad keys: " <> show ks)) (parseKeys ks))
      tick = execStateT (handleEvent config EvTick)
      textOf = B.toText . docBuffer . edDoc
      opened = do
        TIO.writeFile path "one\n"
        d <- either (fail . T.unpack) pure =<< loadDocument path
        pure (newEditor (24, 80) d)
  createDirectoryIfMissing True dir
  -- Clean: the buffer follows the file.
  clean <- opened
  TIO.writeFile path "two lines\nnow\n"
  followed <- tick clean
  again <- tick followed
  undone <- typeKeys "u" followed
  -- Modified: reported once, kept, and :w refuses.
  dirty <- typeKeys "i x esc" =<< opened
  TIO.writeFile path "from outside\n"
  warned <- tick dirty
  quiet <- tick warned {edStatus = Nothing}
  refused <- typeKeys ": w ret" warned
  onDisk <- TIO.readFile path
  forced <- typeKeys ": w ! ret" refused
  forcedDisk <- TIO.readFile path
  -- Our own save is not a change on disk.
  saved <- tick =<< typeKeys ": w ret" =<< typeKeys "i y esc" forced
  removeDirectoryRecursive dir
  pure
    [ test "an unmodified buffer is reloaded" (assertEqual ("two lines\nnow" :: Text, False) (textOf followed, docDirty (edDoc followed)))
    , test "and says so" (assertEqual True (maybe False (T.isInfixOf "changed on disk" . statusText) (edStatus followed)))
    , test "the reload can be undone" (assertEqual "one" (textOf undone))
    , test "nothing more to notice on the next tick" (assertEqual (docVersion (edDoc followed)) (docVersion (edDoc again)))
    , test "a modified buffer is kept" (assertEqual "xone" (textOf warned))
    , test "and the change is reported" (assertEqual True (maybe False (T.isInfixOf ":w!" . statusText) (edStatus warned)))
    , test "once" (assertEqual Nothing (statusText <$> edStatus quiet))
    , test ":w refuses to overwrite it" (assertEqual ("from outside\n", True) (onDisk, docDirty (edDoc refused)))
    , test ":w! overwrites it" (assertEqual ("xone\n", False) (forcedDisk, docDirty (edDoc forced)))
    , test "a save of our own is not reported" (assertEqual (Nothing, "xyone") (statusText <$> (edStatus saved >>= noWrite), textOf saved))
    ]
  where
    statusText (Status _ t) = t
    noWrite st@(Status _ t) = if "written" `T.isInfixOf` t then Nothing else Just st

-- | @&@ lines selections up in columns.
alignTests :: IO [Test]
alignTests = do
  config <- either (fail . show) pure defaultConfig
  let start t = newEditor (24, 80) (newDocument Nothing (buf t))
      typeKeys ks ed = foldlM (\e k -> execStateT (handleEvent config (EvKey k)) e) ed (fromMaybe (error ("bad keys: " <> show ks)) (parseKeys ks))
      textAfter t ks = B.toText . docBuffer . edDoc <$> typeKeys ks (start t)
  oneColumn <- textAfter "a = 1\nbb = 2\nccc = 3" "% s = ret &"
  twoColumns <- textAfter "a,b,c\nxx,y,zzz\nq,rrrr,s" "% s , ret &"
  tabs <- textAfter "\ta=1\n    bb=2" "% s = ret &"
  ragged <- textAfter "a=1=2\nbbb=3" "% s = ret &"
  multi <- typeKeys "% &" (start "a\nb")
  selected <- typeKeys "% s = ret &" (start "a = 1\nbb = 2")
  pure
    [ test "one column" (assertEqual ("a   = 1\nbb  = 2\nccc = 3" :: Text) oneColumn)
    , test "two columns, the second after the first is padded" (assertEqual "a ,b   ,c\nxx,y   ,zzz\nq ,rrrr,s" twoColumns)
    , test "display columns: a tab is as wide as tab-width" (assertEqual "\ta =1\n    bb=2" tabs)
    , test "a line with fewer selections" (assertEqual "a  =1=2\nbbb=3" ragged)
    , test "a selection over lines is refused" (assertEqual ("a\nb", True) (B.toText (docBuffer (edDoc multi)), maybe False isError (edStatus multi)))
    , test "the selections move with the text" (assertEqual [(Pos 0 3, Pos 0 3), (Pos 1 3, Pos 1 3)] [(rangeAnchor r, rangeHead r) | r <- ranges (docSelection (edDoc selected))])
    ]
  where
    isError (Status sev _) = sev == Error
