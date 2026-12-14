-- | The LSP client: protocol, sync, edits, and a real server.
module Test.Lsp
  ( lspProtocolTests
  , syncTests
  , lspEditTests
  , completionMenuTests
  , lspTests
  ) where

import Control.Monad.Trans.State.Strict (execStateT)
import Data.ByteString qualified as BS
import Data.Foldable (foldlM)
import Data.Maybe (fromMaybe)
import Him.App (handleEvent)
import Him.Buffer qualified as B
import Him.Config.Default (defaultConfig)
import Him.Document
import Him.Editor
import Him.Event (Event (..))
import Him.File (loadDocument)
import System.Directory (Permissions (..), createDirectoryIfMissing, emptyPermissions, findExecutable, getTemporaryDirectory, setOwnerExecutable, setPermissions)
import Him.Lsp.Config (ServerConfig (..), server)
import Him.Lsp.Server (resolveServer)
import Him.Picker
import Him.Lsp.Protocol
import Him.Lsp.State (Attachment (..), Completion (..), DocLsp (..), ServerInfo (..), ShownDiagnostic (..), Sync (..), followChanges, shownDiagnostics)
import Him.Lsp.Sync (syncMessages)
import Him.Lsp.Edit
import Data.Maybe (isJust)
import Him.Json hiding (path)
import Him.Json qualified as J
import Him.Key
import Him.Mode (Mode (..))
import Him.Position (Pos (..))
import Him.Selection
import Data.Foldable (toList)
import Data.Text qualified as T
import Test.Harness
import Test.Util

lspProtocolTests :: [Test]
lspProtocolTests =
  [ test "framing: messages split anywhere come out whole" $
      let msgs = [JObject [("id", JInt n), ("x", JString "æ漢\r\n")] | n <- [1 .. 3]]
          stream = BS.concat (map frameMessage msgs)
          feedAll = go emptyFramer
          go f (c : cs) = let (out, f') = feedFramer f c in out <> go f' cs
          go _ [] = []
          expected = map renderJson msgs
       in assertEqual [] [n | n <- [0 .. BS.length stream], let (a, z) = BS.splitAt n stream, feedAll [a, z] /= expected]
  , test "framing: byte by byte" $
      assertEqual [renderJson (JArray [])] (fst (foldl (\(out, f) b -> let (o, f') = feedFramer f (BS.singleton b) in (out <> o, f')) ([], emptyFramer) (BS.unpack (frameMessage (JArray [])))))
  , test "framing: header case and extra headers" $
      assertEqual (["{}"], emptyFramer) (feedFramer emptyFramer "content-length: 2\r\nContent-Type: x\r\n\r\n{}")
  , test "URIs round-trip with odd characters" $
      let p = "/tmp/a b/æ#%.hs" in assertEqual (Just p, "file:///tmp/a%20b/%C3%A6%23%25.hs") (uriToPath (pathToUri p), pathToUri p)
  , test "columns in UTF-8, UTF-16 and UTF-32" $
      let line = "aé😀b"
       in assertEqual ([1, 3, 7], [1, 2, 4], [1, 2, 3], 3) (map (toLspColumn Utf8 line) [1, 2, 3], map (toLspColumn Utf16 line) [1, 2, 3], map (toLspColumn Utf32 line) [1, 2, 3], fromLspColumn Utf16 line 4)
  , test "classifying messages" $
      assertEqual
        [Reply 1 (Right JNull), Reply 2 (Left "bad"), ServerRequest (JInt 7) "workspace/configuration" JNull, Notification "x" JNull]
        (map classify [JObject [("id", JInt 1), ("result", JNull)], JObject [("id", JInt 2), ("error", JObject [("message", JString "bad")])], JObject [("id", JInt 7), ("method", JString "workspace/configuration")], JObject [("method", JString "x")]])
  , test "diagnostics" $
      assertEqual
        (Just ("/a.c", [((1, 2), (1, 5), SevWarning, "unused", "clang")]))
        (fmap (map (\d -> (diagStart d, diagEnd d, diagSeverity d, diagMessage d, diagSource d))) <$> parseDiagnostics (JObject [("uri", JString "file:///a.c"), ("diagnostics", JArray [JObject [("range", rng 1 2 1 5), ("severity", JInt 2), ("message", JString "unused"), ("source", JString "clang")]])]))
  , test "locations and location links" $
      assertEqual [Location "/a" (3, 4), Location "/b" (5, 6)]
        (parseLocations (JArray [JObject [("uri", JString "file:///a"), ("range", rng 3 4 3 5)], JObject [("targetUri", JString "file:///b"), ("targetSelectionRange", rng 5 6 5 7), ("targetRange", rng 0 0 9 0)]]))
  , test "hover contents" $
      assertEqual ["```haskell", "f :: Int", "```"] (parseHover (JObject [("contents", JObject [("kind", JString "markdown"), ("value", JString "\n```haskell\nf :: Int\n```\n")])]))
  , test "snippets become plain text" $
      assertEqual ["foo(x, y)", "if  then", "a$b", "choice"] (map stripSnippet ["foo(${1:x}, ${2:y})$0", "if $1 then", "a\\$b", "${1|choice,other|}"])
  , test "completion items" $
      assertEqual [("print", "print()", Just ((0, 0), (0, 2)))]
        [(ciLabel c, ciInsert c, ciReplace c) | c <- parseCompletion (JObject [("items", JArray [JObject [("label", JString "print"), ("insertTextFormat", JInt 2), ("textEdit", JObject [("range", rng 0 0 0 2), ("newText", JString "print($0)")])]])])]
  ]
  where
    rng a b c d = JObject [("start", JObject [("line", JInt a), ("character", JInt b)]), ("end", JObject [("line", JInt c), ("character", JInt d)])]

syncTests :: [Test]
syncTests =
  [ test "the first sync opens the document" (assertEqual ["textDocument/didOpen"] (methods (fst (syncMessages info fresh (docAt 1 "ab")))))
  , test "an edit is sent as one range change" $
      let (_, at1) = syncMessages info fresh (docAt 1 "ab\ncd")
          (msgs, _) = syncMessages info at1 (docAt 2 "ab\ncdX")
       in assertEqual
            [Just (JArray [JObject [("range", rangeOf 1 2 1 2), ("text", JString "X")]])]
            [J.path ["params", "contentChanges"] m | m <- msgs]
  , test "an undo back to the sent text sends nothing" $
      let (_, at1) = syncMessages info fresh (docAt 1 "ab")
       in assertEqual [] (fst (syncMessages info at1 (docAt 2 "ab")))
  , test "a save is reported once" $
      let (_, at1) = syncMessages info fresh (docAt 1 "ab")
          saved = (docAt 1 "ab") {docSaves = 1}
          (msgs, at2) = syncMessages info at1 saved
       in assertEqual (["textDocument/didSave"], []) (methods msgs, methods (fst (syncMessages info at2 saved)))
  , test "a full-sync server gets the whole text" $
      let full = fmap (\i -> i {siSync = SyncFull}) info
          (_, at1) = syncMessages full fresh (docAt 1 "ab")
       in assertEqual [Just (JArray [JObject [("text", JString "ab!\n")]])] [J.path ["params", "contentChanges"] m | m <- fst (syncMessages full at1 (docAt 2 "ab!"))]
  , test "diagnostics follow a line added above" $
      assertEqual [((2, 0), (2, 2))] (spans (moved "ab\ncd" "x\nab\ncd" [diag (1, 0) (1, 2)]))
  , test "diagnostics follow typing before them on their line (in the server's units)" $
      assertEqual [((0, 6), (0, 8))] (spans (moved "a = bc" "aé = bc" [diag (0, 4) (0, 6)]))
  , test "typing inside a diagnostic widens it" $
      assertEqual [((0, 4), (0, 7))] (spans (moved "a = bc" "a = bXc" [diag (0, 4) (0, 6)]))
  , test "a diagnostic whose text is replaced is dropped" $
      assertEqual [] (spans (moved "a = bc" "a = z" [diag (0, 4) (0, 6)]))
  , test "edits on two lines (a rename) keep a diagnostic on a line between" $
      assertEqual [((1, 0), (1, 2))] (spans (moved "add\nxy\nadd" "plus\nxy\nplus" [diag (1, 0) (1, 2)]))
  , test "edits on two lines keep a diagnostic before the second edit on its line" $
      assertEqual [((1, 0), (1, 2))] (spans (moved "add\nxy add" "plus\nxy plus" [diag (1, 0) (1, 2)]))
  , test "diagnostics before a change stay, also for a full-sync server" $
      let full = fmap (\i -> i {siSync = SyncFull}) info
          (_, at1) = syncMessages full fresh (docAt 1 "ab\ncd")
          (_, at2) = syncMessages full at1 (docAt 2 "ab\ncd\nef")
       in assertEqual [((0, 0), (0, 1))] (spans (followChanges (concatMap snd (reverse (atChanges at2))) [diag (0, 0) (0, 1)]))
  ]
  where
    diag s e = Diagnostic s e SevError "x" "" JNull
    spans = map (\d -> (diagStart d, diagEnd d))
    -- Diagnostics published for the first text, moved to the second's.
    moved a b ds =
      let (_, at1) = syncMessages info fresh (docAt 1 a)
          (_, at2) = syncMessages info at1 (docAt 2 b)
       in followChanges (concatMap snd (reverse (atChanges at2))) ds
    info = Just (ServerInfo Utf8 [] [] SyncIncremental "fake" "/" JNull)
    fresh = Attachment "fake" "/x.c" "c" (-1) Nothing 0 []
    docAt v t = (newDocument (Just "/x.c") (buf t)) {docVersion = v}
    methods = map (\m -> fromMaybe "" (J.path ["method"] m >>= asText))
    rangeOf a b c d = JObject [("start", JObject [("line", JInt a), ("character", JInt b)]), ("end", JObject [("line", JInt c), ("character", JInt d)])]

lspEditTests :: [Test]
lspEditTests =
  [ test "edits apply from the end, positions in the old text" $
      assertEqual "int  y = 1;\nint z;" (B.toText (applyTextEdits Utf8 [TextEdit (0, 4) (0, 5) " y", TextEdit (1, 4) (1, 5) "z"] (buf "int x = 1;\nint w;")))
  , test "insertions at one place keep their order" $
      assertEqual "ab" (B.toText (applyTextEdits Utf8 [TextEdit (0, 0) (0, 0) "a", TextEdit (0, 0) (0, 0) "b"] (buf "")))
  , test "UTF-16 columns" (assertEqual "😀X" (B.toText (applyTextEdits Utf16 [TextEdit (0, 2) (0, 3) "X"] (buf "😀y"))))
  , test "an edit past the end appends" (assertEqual "a\nb" (B.toText (applyTextEdits Utf8 [TextEdit (5, 0) (5, 0) "\nb"] (buf "a"))))
  , test "workspace edits: changes and documentChanges" $
      let e = JObject [("newText", JString "x"), ("range", JObject [("start", pos 0 0), ("end", pos 0 1)])]
       in assertEqual
            ([("/a", [TextEdit (0, 0) (0, 1) "x"])], [("/b", [TextEdit (0, 0) (0, 1) "x"])])
            ( parseWorkspaceEdit (JObject [("changes", JObject [("file:///a", JArray [e])])])
            , parseWorkspaceEdit (JObject [("documentChanges", JArray [JObject [("textDocument", JObject [("uri", JString "file:///b")]), ("edits", JArray [e])]])])
            )
  ]
  where
    pos l c = JObject [("line", JInt l), ("character", JInt c)]

-- | The completion menu as in Helix, on a menu made by hand (no server):
-- @pri@ typed, three items offered.
completionMenuTests :: IO [Test]
completionMenuTests = do
  config <- either (fail . T.unpack) pure defaultConfig
  let item l = CompletionItem l "" l Nothing l l [] JNull
      items = map item ["print", "println", "private"]
      start =
        let ed = newEditor (24, 80) ((newDocument Nothing (buf "pri")) {docSelection = single (point (Pos 0 3))})
         in ed {edMode = Insert, edCompletion = Just (Completion (docId (edDoc ed)) (0, 0) items items Nothing (docVersion (edDoc ed), "pri"))}
      run ed k = execStateT (handleEvent config (EvKey k)) ed
      after ks = foldlM run start (fromMaybe (error ks) (parseKeys (T.pack ks)))
      text = B.toText . docBuffer . edDoc
      shown = maybe [] (map ciLabel . cmShown) . edCompletion
  ret <- after "ret"
  tab <- after "tab"
  typedOn <- after "tab tab ("
  accepted <- after "tab ret"
  escaped <- after "esc"
  filtered <- after "n"
  spaced <- after "n space"
  moved <- after "left"
  erased <- after "backspace"
  pure
    [ test "nothing is selected at first: ret breaks the line and closes the menu" $
        assertEqual ("pri\n", Nothing, Insert) (text ret, edCompletion ret, edMode ret)
    , test "tab puts the first item in the text and keeps the menu" $
        assertEqual ("print", Just (Just 0)) (text tab, cmSelected <$> edCompletion tab)
    , test "typing a non-word character keeps the item and closes the menu (auto-pairs closes the bracket)" $
        assertEqual ("println()", Nothing) (text typedOn, edCompletion typedOn)
    , test "ret accepts the selected item" $
        assertEqual ("print", Nothing, Insert) (text accepted, edCompletion accepted, edMode accepted)
    , test "esc closes the menu and stays in insert mode" $
        assertEqual ("pri", Nothing, Insert) (text escaped, edCompletion escaped, edMode escaped)
    , test "a word character filters the menu" (assertEqual ["print", "println"] (shown filtered))
    , test "a space closes the menu" (assertEqual Nothing (edCompletion spaced))
    , test "moving the cursor closes the menu" (assertEqual Nothing (edCompletion moved))
    , test "backspace filters again" (assertEqual ["print", "println", "private"] (shown erased))
    ]

-- | The LSP client against clangd, when it is installed.
lspTests :: IO [Test]
lspTests = (<>) <$> resolveTests <*> clangdTests

-- | Picking the installed server among a language's candidates.
resolveTests :: IO [Test]
resolveTests = do
  dir <- getTemporaryDirectory
  let qt = dir <> "/him-test-resolve/Qt"
      fakeServer version = do
        createDirectoryIfMissing True (qt <> "/" <> version <> "/gcc_64/bin")
        writeFile (qt <> "/" <> version <> "/gcc_64/bin/qmlls") "#!/bin/sh\n"
        setPermissions (qt <> "/" <> version <> "/gcc_64/bin/qmlls") (setOwnerExecutable True emptyPermissions {readable = True, writable = True})
  mapM_ fakeServer ["6.9.1", "6.12.0"]
  createDirectoryIfMissing True (qt <> "/Tools")
  let candidates cs = (server "him-no-such-server" ["--a"] [] "x") {scFallbacks = cs}
  missing <- resolveServer (candidates [("him-no-such-server-either", [])])
  onPath <- resolveServer (candidates [("sh", ["-s"]), ("him-no-such-server-either", [])])
  versioned <- resolveServer (candidates [(qt <> "/*/gcc_64/bin/qmlls", [])])
  pure
    [ test "no candidate installed: the ones tried" $
        assertEqual (Left ["him-no-such-server", "him-no-such-server-either"]) (scCommand <$> missing)
    , test "the first installed candidate, with its arguments" $
        assertEqual (Right ["-s"]) (scArgs <$> onPath)
    , test "a * directory: the highest version first" $
        assertEqual (Right (qt <> "/6.12.0/gcc_64/bin/qmlls")) (scCommand <$> versioned)
    ]

clangdTests :: IO [Test]
clangdTests = do
  clangd <- findExecutable "clangd"
  case clangd of
    Nothing -> pure [test "clangd not found: skipped" (Right ())]
    Just _ -> do
      config <- either (fail . T.unpack) pure defaultConfig
      dir <- getTemporaryDirectory
      let project = dir <> "/him-test-lsp"
          file = project <> "/main.c"
      createDirectoryIfMissing True project
      writeFile file "int add(int a, int b) { return a + b; }\nint main(void) {\n    int x = add(1, \"two\");\n    return x;\n}\n"
      writeFile (project <> "/compile_flags.txt") "-std=c11\n"
      rt <- testRuntime config
      doc <- either (fail . T.unpack) pure =<< loadDocument file
      let start = newEditor (24, 80) doc
          run ed k = execStateT (handleEvent config (EvKey k)) ed
          keys ks ed = foldlM run ed (fromMaybe (error ks) (parseKeys (T.pack ks)))
          diagnosed ed = not (null (shownDiagnostics (edLsp ed) (docLsp (edDoc ed)) (docBuffer (edDoc ed))))
          errorsOn ed = [(sdLine sd, sdSeverity sd) | sd <- shownDiagnostics (edLsp ed) (docLsp (edDoc ed)) (docBuffer (edDoc ed)), sdSeverity sd == SevError]
      attached <- settleUntil config rt 20000 diagnosed =<< execStateT (handleEvent config (EvResize 24 80)) start
      -- Line 2 is `    int x = add(1, "two");`: add at 12, "two" at 19-23.
      let selecting l a b ed = ed {edDoc = (edDoc ed) {docSelection = single (Range (Pos l a) (Pos l b) Nothing)}}
      hovered <- settleUntil config rt 10000 (isJust . edPopup) =<< keys "space k" (selecting 2 12 12 attached)
      defined <- settleUntil config rt 10000 ((/= Pos 2 12) . rangeHead . primary . docSelection . edDoc) =<< keys "g d" (selecting 2 12 12 attached)
      fixed <- settleUntil config rt 20000 (null . errorsOn) =<< keys "c 2 esc" (selecting 2 19 23 attached)
      -- Completion: type "ad" on a new line; the menu opens by itself.
      menu <- settleUntil config rt 10000 (isJust . edCompletion) =<< keys "g g j o a d" fixed
      accepted <- keys "tab ret" menu
      let ex line ed = foldlM run ed ([plain (KChar ':')] <> map (\c -> plain (KChar c)) (T.unpack line) <> [plain KEnter])
          isAttached ed = case docLsp (edDoc ed) of LspAttached _ -> True; _ -> False
      -- Rename add -> plus (cursor on its definition).
      -- (After the completion above the text is: the add function, main,
      -- the completed word, then `    int x = add(1, 2);` on line 3.)
      renamed <- settleUntil config rt 10000 (("plus" `T.isInfixOf`) . B.lineAt 0 . docBuffer . edDoc) =<< keys "space r backspace backspace backspace p l u s ret" . selecting 0 4 4 =<< keys "esc" accepted
      -- Symbols, signature help, code actions.
      symbolsShown <- settleUntil config rt 10000 (isJust . edPicker) =<< keys "space s" renamed
      actionsShown <- settleUntil config rt 10000 (isJust . edPicker) =<< keys "space a" (selecting 3 12 21 renamed)
      -- (This one edits the text, so it comes after the others.)
      signature <- settleUntil config rt 10000 (isJust . edPopup) =<< keys "g g j o p l u s (" renamed

      -- Formatting.
      let ugly = "int  main( void ){return 0;}\n"
      writeFile (project <> "/ugly.c") ugly
      uglyDoc <- either (fail . T.unpack) pure =<< loadDocument (project <> "/ugly.c")
      uglyOpen <- settleUntil config rt 20000 isAttached =<< execStateT (handleEvent config (EvResize 24 80)) (newEditor (24, 80) uglyDoc)
      formatted <- settleUntil config rt 10000 ((/= T.strip (T.pack ugly)) . B.toText . docBuffer . edDoc) =<< ex "format" uglyOpen
      -- = formats the selection only: the second line, not the first.
      writeFile (project <> "/part.c") "int  a( void ){return 0;}\nint  b( void ){return 0;}\n"
      partDoc <- either (fail . T.unpack) pure =<< loadDocument (project <> "/part.c")
      partOpen <- settleUntil config rt 20000 isAttached =<< execStateT (handleEvent config (EvResize 24 80)) (newEditor (24, 80) partDoc)
      partFormatted <- settleUntil config rt 10000 ((/= "int  b( void ){return 0;}") . B.lineAt 1 . docBuffer . edDoc) =<< keys "j x =" partOpen
      -- So does :format typed in select mode.
      exPartFormatted <- settleUntil config rt 10000 ((/= "int  b( void ){return 0;}") . B.lineAt 1 . docBuffer . edDoc) =<< ex "format" =<< keys "j v x" partOpen
      -- Apply a code action (clangd's tweaks are commands, whose edits come
      -- back as a workspace/applyEdit request), in a file of its own.
      writeFile (project <> "/act.c") "int add(int a, int b) { return a + b; }\nint main(void) {\n    int x = add(1, 2) * 3;\n    return x;\n}\n"
      actDoc <- either (fail . T.unpack) pure =<< loadDocument (project <> "/act.c")
      actOpen <- settleUntil config rt 20000 isAttached =<< execStateT (handleEvent config (EvResize 24 80)) (newEditor (24, 80) actDoc)
      picked <- settleUntil config rt 10000 (isJust . edPicker) =<< keys "space a" (selecting 2 12 20 actOpen)
      -- Workspace symbols, asked again as the query changes.
      symbolsFound <-
        settleUntil config rt 10000 (maybe False (any ((== "add") . piLabel) . matchList) . edPicker)
          =<< keys "space S a d d" actOpen
      -- Completing printf without stdio.h adds the include (clangd sends it
      -- with the item).
      writeFile (project <> "/imp.c") "int main(void) {\n    return 0;\n}\n"
      impDoc <- either (fail . T.unpack) pure =<< loadDocument (project <> "/imp.c")
      impOpen <- settleUntil config rt 20000 isAttached =<< execStateT (handleEvent config (EvResize 24 80)) (newEditor (24, 80) impDoc)
      impMenu <- settleUntil config rt 10000 (maybe False (any (T.isInfixOf "printf" . ciLabel) . cmShown) . edCompletion) =<< keys "j o p r i n t f" impOpen
      imported <- settleUntil config rt 10000 (T.isPrefixOf "#include <stdio.h>" . B.lineAt 0 . docBuffer . edDoc) =<< keys "tab ret" impMenu
      extracted <- settleUntil config rt 10000 (T.isInfixOf "placeholder" . B.toText . docBuffer . edDoc) =<< keys "e x t r a c t ret" picked
      -- Server commands (last: a restart replaces the server the states
      -- above were talking to).
      infoShown <- ex "lsp-info" attached
      stopped <- ex "lsp-stop" attached
      restarted <- settleUntil config rt 20000 (\ed -> isAttached ed && diagnosed ed) =<< ex "lsp-restart" attached
      startedAgain <- settleUntil config rt 20000 isAttached =<< ex "lsp-start" stopped
      pure
        [ test "= formats the selected line only" $
            assertEqual (True, "int  a( void ){return 0;}") (T.isPrefixOf "int b(void)" (B.lineAt 1 (docBuffer (edDoc partFormatted))), B.lineAt 0 (docBuffer (edDoc partFormatted)))
        , test ":format in select mode formats the selection only" $
            assertEqual (True, "int  a( void ){return 0;}") (T.isPrefixOf "int b(void)" (B.lineAt 1 (docBuffer (edDoc exPartFormatted))), B.lineAt 0 (docBuffer (edDoc exPartFormatted)))
        , test "the document attaches to clangd" (assertEqual True (case docLsp (edDoc attached) of LspAttached _ -> True; _ -> False))
        , test "an error is reported on its line" (assertEqual [(2, SevError)] (take 1 (errorsOn attached)))
        , test "hover shows a popup" (assertEqual True (isJust (edPopup hovered)))
        , test "g d goes to the definition of add" (assertEqual (Pos 0 4) (rangeHead (primary (docSelection (edDoc defined)))))
        , test "fixing the error clears it" (assertEqual [] (errorsOn fixed))
        , test "space r renames every use" $
            assertEqual (True, True) ("int plus(" `T.isPrefixOf` B.lineAt 0 (docBuffer (edDoc renamed)), "plus(1" `T.isInfixOf` B.lineAt 3 (docBuffer (edDoc renamed)))
        , test "space s lists the symbols" $
            assertEqual True (maybe False (\p -> all (`elem` map (T.strip . piLabel) (toList (pkItems p))) ["plus", "main"]) (edPicker symbolsShown))
        , test "typing ( shows the signature" $
            assertEqual (Just "signature", True) (infoTitle <$> edPopup signature, maybe False (any (T.isInfixOf "int a" . fst) . infoRows) (edPopup signature))
        , test "space a lists code actions" (assertEqual (Just "code actions") (pkTitle <$> edPicker actionsShown))
        , test "space S finds workspace symbols as you type" (assertEqual (Just "workspace symbols") (pkTitle <$> edPicker symbolsFound) >> assertEqual True (maybe False (any ((== "add") . piLabel) . matchList) (edPicker symbolsFound)))
        , test "a completion brings its import" $
            assertEqual ("#include <stdio.h>", True) (B.lineAt 0 (docBuffer (edDoc imported)), "printf" `T.isInfixOf` B.toText (docBuffer (edDoc imported)))
        , test "a picked code action is applied" (assertEqual True (T.isInfixOf "placeholder" (B.toText (docBuffer (edDoc extracted)))))
        , test ":format formats the file" (assertEqual "int main(void) { return 0; }" (T.strip (B.toText (docBuffer (edDoc formatted)))))
        , test ":lsp-info names the server" (assertEqual True (maybe False (\(Status _ m) -> "clangd" `T.isInfixOf` m) (edStatus infoShown)))
        , test ":lsp-stop detaches and drops the diagnostics" (assertEqual (LspNone, False) (docLsp (edDoc stopped), diagnosed stopped))
        , test ":lsp-restart attaches again and diagnostics return" (assertEqual (True, True) (isAttached restarted, diagnosed restarted))
        , test ":lsp-start starts a stopped server" (assertEqual True (isAttached startedAgain))
        , test "typing a word opens the completion menu" $
            assertEqual (True, Completing) (any ((== "add") . ciInsert) (maybe [] cmShown (edCompletion menu)), keymapMode menu)
        , test "ret inserts the selected completion" $
            assertEqual (True, Nothing) ("add" `T.isPrefixOf` T.strip (B.lineAt 2 (docBuffer (edDoc accepted))), edCompletion accepted)
        ]
