-- | Selecting by syntax and indenting with tree-sitter (ADR syntax-tree),
-- through the keys, with the Rust and Python grammars when they are built.
module Test.SyntaxTree
  ( syntaxSelectTests
  , syntaxTreeTests
  ) where

import Control.Monad.Trans.State.Strict (execStateT)
import Data.Foldable (foldlM)
import Data.Maybe (fromMaybe, isJust)
import Data.Text (Text)
import Data.Text qualified as T
import Him.App (handleEvent)
import Him.Buffer qualified as B
import Him.Config.Default (defaultConfig)
import Him.Document
import Him.Editor
import Him.Event (Event (..))
import Him.Key
import Him.Options (Options (..))
import Him.Position (Pos (..))
import Him.Selection
import Him.Syntax
import Him.Syntax.TreeSitter (findRuntime)
import Him.SyntaxSelect
import Test.Harness
import Test.Util

-- | The pure choices.
syntaxSelectTests :: [Test]
syntaxSelectTests =
  [ test "expand: the smallest larger node" $
      assertEqual (Just (p 0 0, p 0 9)) (expandSpan (p 0 2, p 0 5) [node 0 2 0 5 [], node 0 0 0 9 [], node 0 0 1 0 []])
  , test "shrink: the first child of the node the span is" $
      assertEqual (Just (p 0 2, p 0 3)) (shrinkSpan (p 0 0, p 0 9) [node 0 0 0 9 [(p 0 2, p 0 3), (p 0 5, p 0 6)]])
  , test "a sibling, else the parent's" $
      assertEqual (Just (p 0 5, p 0 6), Just (p 1 0, p 1 3))
        ( siblingSpan True [node 0 2 0 3 [], node 0 0 0 9 [(p 0 2, p 0 3), (p 0 5, p 0 6)]]
        , siblingSpan True [node 0 5 0 6 [], node 0 0 0 9 [(p 0 2, p 0 3), (p 0 5, p 0 6)], node 0 0 2 0 [(p 0 0, p 0 9), (p 1 0, p 1 3)]]
        )
  , test "the innermost object around a position" $
      assertEqual (Just (p 1 0, p 2 0)) (objectAt (p 1 4) [(p 0 0, p 5 0), (p 1 0, p 2 0), (p 3 0, p 4 0)])
  , test "the next and previous objects" $
      assertEqual (Just (p 3 0, p 4 0), Just (p 1 0, p 2 0)) (nextObject True (p 1 4) objects, nextObject False (p 3 2) objects)
  ]
  where
    p = Pos
    node a b c d = SyntaxNode (p a b) (p c d)
    objects = [(p 0 0, p 1 0), (p 1 0, p 2 0), (p 3 0, p 4 0)]

rust :: Text
rust =
  T.unlines
    [ "fn one(a: i32, b: i32) -> i32 {"
    , "    let x = a + b;"
    , "    x"
    , "}"
    , ""
    , "struct Point {"
    , "    x: i32,"
    , "    y: i32,"
    , "}"
    , ""
    , "fn two() {"
    , "    call(1, 2);"
    , "}"
    ]

-- | Spaces, four to a level (the default is tabs).
withSpaces :: Editor -> Editor
withSpaces ed = ed {edOptions = (edOptions ed) {optExpandTab = True, optTabWidth = 4}}

syntaxTreeTests :: IO [Test]
syntaxTreeTests =
  findRuntime "rust" >>= \case
    Nothing -> pure [test "tree-sitter runtime not found: skipped" (Right ())]
    Just _ -> do
      config <- either (fail . show) pure defaultConfig
      rt <- testRuntime config
      let typeKeys ks ed = foldlM (\e k -> execStateT (handleEvent config (EvKey k)) e) ed (fromMaybe (error ("bad keys: " <> show ks)) (parseKeys ks))
          -- A document with its syntax tree, the cursor at a position.
          open path t at = do
            let d = newDocument (Just path) (B.fromText t)
                ed = withSpaces (newEditor (24, 80) d {docSelection = single (point at)})
            started <- execStateT (handleEvent config (EvResize 24 80)) ed
            settleUntil config rt 5000 (isJust . siTree . docSyntax . edDoc) started
          sel e = [(rangeAnchor r, rangeHead r) | r <- ranges (docSelection (edDoc e))]
          textOf = B.toText . docBuffer . edDoc
          on at ks = typeKeys ks =<< open "x.rs" rust at
      tree <- open "x.rs" rust (Pos 1 12)
      grown <- typeKeys "A-o" tree
      grownTwice <- typeKeys "A-o A-o" tree
      back <- typeKeys "A-o A-o A-i" tree
      backTwice <- typeKeys "A-o A-o A-i A-i" tree
      next <- typeKeys "A-n" tree
      prev <- on (Pos 1 16) "A-p"
      children <- on (Pos 0 7) "A-o A-I"
      siblings <- on (Pos 6 4) "A-o A-a"
      insideF <- on (Pos 1 6) "m i f"
      aroundF <- on (Pos 1 6) "m a f"
      aroundT <- on (Pos 6 6) "m a t"
      param <- on (Pos 0 15) "m a a"
      nextF <- on (Pos 1 6) "m n f"
      prevF <- on (Pos 11 4) "m p f"
      edited <- typeKeys "A-o" =<< typeKeys "g g i z z esc" tree
      -- Indentation.
      newLine <- on (Pos 1 6) "A ret y esc"
      openBelow <- on (Pos 0 0) "o y esc"
      openAbove <- on (Pos 2 4) "O y esc"
      closing <- typeKeys "i ret esc" =<< open "y.rs" "fn f() {}\n" (Pos 0 8)
      python <- typeKeys "A ret y esc" =<< open "x.py" "def f(x):\n" (Pos 0 0)
      plain <- typeKeys "A ret y esc" (withSpaces (newEditor (24, 80) (newDocument (Just "x.txt") (B.fromText "  a\n"))))
      pyBody <- typeKeys "A ret y esc" =<< open "x.py" "class A:\n    def f(x):\n        x = 1\n" (Pos 2 0)
      pyReturn <- typeKeys "A ret y esc" =<< open "x.py" "def f(x):\n    return 1\n" (Pos 1 0)
      pure
        [ test "the tree arrives with the highlighting" (assertEqual True (isJust (siTree (docSyntax (edDoc tree)))))
        , test "A-o: the expression around the identifier" (assertEqual [(Pos 1 12, Pos 1 16)] (sel grown))
        , test "A-o again: the statement" (assertEqual [(Pos 1 4, Pos 1 17)] (sel grownTwice))
        , test "A-i goes back through the expansions" (assertEqual ([(Pos 1 12, Pos 1 16)], [(Pos 1 12, Pos 1 12)]) (sel back, sel backTwice))
        , test "A-n: the next sibling" (assertEqual [(Pos 1 16, Pos 1 16)] (sel next))
        , test "A-p: the previous sibling" (assertEqual [(Pos 1 12, Pos 1 12)] (sel prev))
        , test "A-I: the children of the node (the parameter around a)" (assertEqual [(Pos 0 7, Pos 0 7), (Pos 0 10, Pos 0 12)] (sel children))
        , test "A-a: the node and its siblings" (assertEqual [(Pos 6 4, Pos 6 9), (Pos 7 4, Pos 7 9)] (sel siblings))
        , test "m i f: the function's body" (assertEqual [(Pos 0 30, Pos 3 0)] (sel insideF))
        , test "m a f: the function" (assertEqual [(Pos 0 0, Pos 3 0)] (sel aroundF))
        , test "m a t: the struct" (assertEqual [(Pos 5 0, Pos 8 0)] (sel aroundT))
        , test "m a a: a parameter" (assertEqual [(Pos 0 15, Pos 0 20)] (sel param))
        , test "m n f: the next function" (assertEqual [(Pos 10 0, Pos 12 0)] (sel nextF))
        , test "m p f: the previous function, cursor at its start" (assertEqual [(Pos 3 0, Pos 0 0)] (sel prevF))
        , test "after an edit the tree is parsed again" (assertEqual ("zz", [(Pos 0 0, Pos 0 3)]) (T.take 2 (textOf edited), sel edited))
        , test "ret in a block indents the new line" (assertEqual "    let x = a + b;\n    y\n" (T.unlines (take 2 (drop 1 (T.lines (textOf newLine))))))
        , test "o after an opening brace indents" (assertEqual "    y" (T.lines (textOf openBelow) !! 1))
        , test "O keeps the block's level" (assertEqual "    y" (T.lines (textOf openAbove) !! 2))
        , test "ret between braces opens the block" (assertEqual "fn f() {\n    \n}\n" (textOf closing))
        , test "Python: a new line after a header is indented" (assertEqual "def f(x):\n    y\n" (textOf python))
        , test "Python: in a method's body, the body's level" (assertEqual "        y" (T.lines (textOf pyBody) !! 3))
        , test "Python: after return, a level less" (assertEqual "y" (T.lines (textOf pyReturn) !! 2))
        , test "no grammar: the line's indentation" (assertEqual "  a\n  y\n" (textOf plain))
        ]
