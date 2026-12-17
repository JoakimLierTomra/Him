-- | The on-board terminal: the emulator, key encoding, the buffer it
-- keeps, and a real shell through a PTY.
module Test.Terminal
  ( terminalTests
  ) where

import Control.Monad.Trans.State.Strict (execStateT)
import Data.Foldable (foldlM, toList)
import Data.List (find)
import Data.Maybe (fromMaybe)
import Data.ByteString.Char8 qualified as BC
import Data.Text (Text)
import Data.Text qualified as T
import Him.Buffer qualified as B
import Him.Config.Default (defaultConfig)
import Him.Document
import Him.Editor
import Him.Event (Event (..))
import Him.Key (parseKeys)
import Him.Mode (Mode (..))
import Him.Position (Pos (..))
import Him.Selection (Range (..), point, primary, single)
import Him.Session (handleEvent)
import Him.Term
import Him.Vt qualified as Vt
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory)
import System.Environment (setEnv)
import System.FilePath ((</>))
import Test.Harness
import Test.Util

screen :: Vt.Vt -> [Text]
screen = map (T.stripEnd . Vt.lineText . Vt.rowLine) . Vt.screenRows

run :: (Int, Int) -> [Text] -> Vt.Vt
run size = foldl (flip Vt.feed) (Vt.newVt size)

key :: Text -> Vt.Vt -> String
key k vt = case parseKeys k of
  Just [k'] -> BC.unpack (encodeKey vt k')
  _ -> error "bad key"

terminalTests :: IO [Test]
terminalTests = do
  defaults <- either (fail . show) pure defaultConfig
  setEnv "SHELL" "/bin/sh"
  let file = (newDocument (Just "t.txt") (buf "one")) {docId = 1}
      typeKeys ks ed = foldlM (\e k -> execStateT (handleEvent defaults (EvKey k)) e) ed (fromMaybe (error ("bad keys: " <> show ks)) (parseKeys ks))
      termText ed = maybe "" (B.toText . docBuffer) (find (isTerm . docKind) (allDocuments ed))
      isTerm = \case
        TermDoc _ -> True
        _ -> False
  rt <- testRuntime defaults
  let settle' = settleUntil defaults rt 5000
  opened <- typeKeys ": t e r m i n a l ret" (newEditor (20, 80) file)
  echoed <- settle' (T.isInfixOf "hi-there" . T.replace "echo hi-there" "" . termText) =<< typeKeys "e c h o space h i - t h e r e ret" opened
  left <- typeKeys "C-q" echoed
  deleted <- typeKeys "x d" left
  back <- typeKeys "space t" left
  again <- typeKeys "space t" back
  tmp <- getTemporaryDirectory
  let dir = tmp </> "him-terminal-enter"
  createDirectoryIfMissing True (dir </> "sub")
  writeFile (dir </> "f.txt") "one\ntwo\nthree\n"
  let chars t = T.intercalate " " [if c == ' ' then "space" else T.singleton c | c <- T.unpack t]
      -- The cursor on a word of the output's last line that has it.
      onWord w ed =
        let d = edDoc ed
            b = docBuffer d
            hits = [(l, T.length pre) | l <- [0 .. B.lineCount b - 1], let (pre, post) = T.breakOn w (B.lineAt l b), not (T.null post)]
         in case reverse hits of
              (l, c) : _ -> ed {edDoc = d {docSelection = single (point (Pos l (c + 1)))}}
              [] -> error ("not in the output: " <> show w)
      outputHas t = T.isInfixOf t . T.replace ("echo " <> t) "" . termText
  listed <- settle' (outputHas "sub f.txt:2:3") =<< typeKeys (chars ("cd " <> T.pack dir <> "; echo sub f.txt:2:3") <> " ret") echoed
  browsing <- typeKeys "C-q" listed
  openedFile <- typeKeys "ret" (onWord "f.txt:2:3" browsing)
  cdTyped <- settle' (T.isInfixOf "cd sub" . termText) =<< typeKeys "ret" (onWord "sub f" browsing)
  inSub <- settle' (outputHas "/him-terminal-enter/sub\n") =<< typeKeys (chars "echo $PWD" <> " ret") cdTyped
  let scrolled = run (3, 10) ["1\r\n2\r\n3\r\n4\r\n5"]
      alt = run (3, 10) ["main", "\ESC[?1049h", "full", "\ESC[?1049l"]
      replied = Vt.takeReplies (run (5, 10) ["ab\ESC[6n"])
      synced = termSync (fst (termFeed "a\r\nb\r\nc\r\nd" (newTermState "sh" (2, 10)))) (buf "")
      (_, syncedBuf, _) = synced
  pure
    [ test "text, carriage return and line feed" $
        assertEqual ["xbc", "d", ""] (screen (run (3, 10) ["abc\rx\r\nd"]))
    , test "an escape sequence split across chunks" $
        assertEqual ["red", "", ""] (screen (run (3, 10) ["\ESC[3", "1mred"]))
    , test "cursor position, then erasing to the line's end" $
        assertEqual ["abcdef", "abX", ""] (screen (run (3, 10) ["abcdef\r\nabcdef", "\ESC[2;3HX\ESC[K"]))
    , test "lines scrolled off the top go to the scrollback" $
        assertEqual (["1", "2"], ["3", "4", "5"]) (map Vt.lineText (toList (Vt.vtScrollback scrolled)), screen scrolled)
    , test "autowrap at the last column" $
        assertEqual ["abcd", "ef", ""] (screen (run (3, 4) ["abcdef"]))
    , test "a wide character takes two cells" $
        assertEqual (0, 3) (Vt.vtCursor (run (3, 10) ["中x"]))
    , test "the alternate screen leaves the main one as it was" $
        assertEqual (["main", "", ""], False) (screen alt, Vt.vtAltScreen alt)
    , test "the cursor position report (6n) is answered" $
        assertEqual ["\ESC[1;3R"] (fst replied)
    , test "DEC line drawing" $
        assertEqual ["┌─┐", "", ""] (screen (run (3, 10) ["\ESC(0lqk\ESC(B"]))
    , test "a smaller screen keeps the cursor's line" $
        assertEqual ["c"] (screen (Vt.resize (1, 10) (run (3, 10) ["a\r\nb\r\nc"])))
    , test "keys: C-c, enter, and arrows in application mode" $
        assertEqual ["\ETX", "\r", "\ESC[A", "\ESCOA"] [key "C-c" v0, key "ret" v0, key "up" v0, key "up" (run (3, 10) ["\ESC[?1h"])]
    , test "a paste in bracketed mode is wrapped, its newlines made returns" $
        assertEqual "\ESC[200~a\rb\ESC[201~" (pasteBytes (run (3, 10) ["\ESC[?2004h"]) "a\nb")
    , test "the buffer holds the scrollback and the screen" $
        assertEqual "a\nb\nc\nd" (B.toText syncedBuf)
    , test ":terminal opens a shell beside the file, in typing mode" $
        assertEqual (Terminal, 2) (edMode opened, length (allDocuments opened))
    , test "what is typed reaches the shell, and its output the buffer" $
        assertEqual True (T.isInfixOf "hi-there" (termText echoed))
    , test "C-q leaves typing mode for normal mode in the output" $
        assertEqual TerminalNormal (keymapMode left)
    , test "space t goes back to the file, and again to the terminal (typing)" $
        assertEqual (Just "t.txt", True, Terminal) (docPath (edDoc back), isTerm (docKind (edDoc again)), edMode again)
    , test "the terminal's output is read-only (d says how to type)" $
        assertEqual (True, True) (termText deleted == termText left, maybe False (\(Status _ m) -> "types at the prompt" `T.isInfixOf` m) (edStatus deleted))
    , test "ret on a file in the output opens it at file:line:column" $
        assertEqual (Just (dir </> "f.txt"), Pos 1 2, Normal) (docPath (edDoc openedFile), rangeHead (primary (docSelection (edDoc openedFile))), edMode openedFile)
    , test "ret on a directory in the output cds the shell to it, typing again" $
        assertEqual (Terminal, True) (edMode inSub, outputHas "/him-terminal-enter/sub\n" inSub)
    , test "the paths a word of output may name" $
        assertEqual
          [ [("src/Foo.hs", Just (12, 5)), ("src/Foo.hs:12:5:", Nothing), ("src/Foo.hs:12:5", Nothing)]
          , [("(src/a.hs),", Nothing), ("(src/a.hs", Nothing), ("src/a.hs", Nothing)]
          , [("b/x.hs", Nothing), ("x.hs", Nothing)]
          , []
          ]
          [ termPathsAt 3 "  src/Foo.hs:12:5: error:"
          , termPathsAt 2 "(src/a.hs),"
          , termPathsAt 0 "b/x.hs"
          , termPathsAt 1 "a  b"
          ]
    ]
  where
    v0 = Vt.newVt (3, 10)
