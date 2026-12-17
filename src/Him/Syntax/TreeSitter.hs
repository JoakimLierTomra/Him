-- | The tree-sitter syntax provider (ADR tree-sitter). It exports one value,
-- 'treeSitter', of the common provider type ("Him.Syntax"); nothing else
-- in the editor knows tree-sitter is involved.
--
-- The runtime is vendored C (@cbits/tree-sitter@). Grammars are compiled
-- shared objects that @him --grammar@ builds into @$HIM_RUNTIME@ or
-- @~/.config/him/runtime@ (@grammars/NAME.so@; packages install them in
-- @/usr/lib/him/runtime@), loaded at run time. Their
-- @highlights.scm@ queries are built into him ("Him.Embedded"); a
-- @queries/LANG/highlights.scm@ in one of those directories replaces one.
module Him.Syntax.TreeSitter
  ( treeSitter
    -- * For tests
  , findRuntime
  , findQuery
  , readQuery
  ) where

import Control.Exception (IOException, SomeException, bracket, try)
import Him.Embedded (embeddedIndents, embeddedQueries, embeddedTextObjects)
import Him.Paths (ownRuntimeDirs)
import Control.Monad (forM, when)
import Data.Array.Unboxed (UArray, bounds, listArray, (!))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Unsafe (unsafeUseAsCStringLen)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.IntMap.Strict (IntMap)
import Data.IntMap.Strict qualified as IntMap
import Data.Map.Strict qualified as Map
import Data.List (groupBy, nub, sort, sortOn)
import Data.Map.Strict (Map)
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Bits (shiftL, (.|.))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8Lenient, encodeUtf8)
import Data.Text.IO qualified as TIO
import Data.Text.Unsafe (lengthWord8, takeWord8)
import Data.Word (Word16, Word32, Word64)
import Foreign.C.String (CString, peekCStringLen)
import Foreign.C.Types (CBool (..), CInt (..))
import Foreign.Marshal.Alloc (alloca)
import Foreign.Marshal.Array (allocaArray, peekArray)
import Foreign.ForeignPtr (ForeignPtr, newForeignPtr, withForeignPtr)
import Foreign.Ptr (FunPtr, Ptr, nullPtr)
import Foreign.Storable (peek, peekByteOff)
import GHC.Int (Int32)
import Him.Buffer (Buffer)
import Him.Buffer qualified as Buffer
import Him.Language (Language (..), grammarFor)
import Him.Position (Pos (..))
import Him.Log (logMsg)
import Him.Regex (Regex, compileLua, compileRegex, matchesRegex)
import Him.Syntax
import System.Directory (doesFileExist)
import System.FilePath ((</>))
import System.Posix.DynamicLinker (RTLDFlags (..), dlopen, dlsym)

data TSParser
data TSTree
data TSQuery
data TSQueryCursor
data TSLanguage

foreign import ccall unsafe "ts_parser_new" c_parser_new :: IO (Ptr TSParser)
foreign import ccall unsafe "ts_parser_delete" c_parser_delete :: Ptr TSParser -> IO ()
foreign import ccall unsafe "ts_parser_set_language" c_parser_set_language :: Ptr TSParser -> Ptr TSLanguage -> IO CBool
foreign import ccall safe "him_ts_parse" c_parse :: Ptr TSParser -> CString -> Word32 -> IO (Ptr TSTree)
foreign import ccall unsafe "ts_tree_delete" c_tree_delete :: Ptr TSTree -> IO ()
foreign import ccall unsafe "ts_language_abi_version" c_abi_version :: Ptr TSLanguage -> IO Word32
foreign import ccall safe "ts_query_new" c_query_new :: Ptr TSLanguage -> CString -> Word32 -> Ptr Word32 -> Ptr CInt -> IO (Ptr TSQuery)
foreign import ccall unsafe "ts_query_pattern_count" c_pattern_count :: Ptr TSQuery -> IO Word32
foreign import ccall unsafe "ts_query_capture_count" c_capture_count :: Ptr TSQuery -> IO Word32
foreign import ccall unsafe "ts_query_capture_name_for_id" c_capture_name :: Ptr TSQuery -> Word32 -> Ptr Word32 -> IO CString
foreign import ccall unsafe "ts_query_string_value_for_id" c_string_value :: Ptr TSQuery -> Word32 -> Ptr Word32 -> IO CString
foreign import ccall unsafe "ts_query_predicates_for_pattern" c_predicates :: Ptr TSQuery -> Word32 -> Ptr Word32 -> IO (Ptr ())
foreign import ccall unsafe "ts_query_cursor_new" c_cursor_new :: IO (Ptr TSQueryCursor)
foreign import ccall unsafe "ts_query_cursor_delete" c_cursor_delete :: Ptr TSQueryCursor -> IO ()
foreign import ccall safe "him_ts_query" c_query :: Ptr TSQueryCursor -> Ptr TSQuery -> Ptr TSTree -> Word32 -> Word32 -> Ptr Word32 -> Word32 -> IO Int32
foreign import ccall unsafe "ts_tree_copy" c_tree_copy :: Ptr TSTree -> IO (Ptr TSTree)
foreign import ccall unsafe "&ts_tree_delete" p_tree_delete :: FunPtr (Ptr TSTree -> IO ())
foreign import ccall unsafe "&ts_parser_delete" p_parser_delete :: FunPtr (Ptr TSParser -> IO ())
foreign import ccall unsafe "ts_language_symbol_count" c_symbol_count :: Ptr TSLanguage -> IO Word32
foreign import ccall unsafe "ts_language_symbol_name" c_symbol_name :: Ptr TSLanguage -> Word16 -> IO CString
foreign import ccall safe "him_ts_chain" c_chain :: Ptr TSTree -> Word32 -> Word32 -> CBool -> CBool -> Ptr Word32 -> Word32 -> IO Int32
foreign import ccall safe "him_ts_indent_context" c_indent_context :: Ptr TSTree -> Word32 -> CBool -> Ptr Word32 -> Word32 -> IO Int32
foreign import ccall "dynamic" callLanguage :: FunPtr (IO (Ptr TSLanguage)) -> IO (Ptr TSLanguage)

-- | The grammar ABI versions this runtime reads (tree-sitter 0.26).
abiRange :: (Word32, Word32)
abiRange = (13, 15)

treeSitter :: SyntaxProvider
treeSitter = SyntaxProvider "tree-sitter" start

-- | A loaded grammar with its compiled highlight query.
data Grammar = Grammar
  { gLanguage :: !(Ptr TSLanguage)
  , gQuery :: !(Ptr TSQuery)
  , gCaptures :: !(IntMap Text)
  -- ^ Capture names by id.
  , gPredicates :: !(IntMap [Predicate])
  -- ^ By pattern index.
  }

data Predicate
  = Equal !Bool !Int !(Either Int Text)
  -- ^ Negated?, capture, another capture or a string.
  | Match !Bool !Int !Regex
  | AnyOf !Bool !Int ![Text]
  | -- | Helix's indent predicates: two captures start on the same line;
    -- a capture is on one line; a capture's node is (not) of a kind.
    SameLine !Bool !Int !Int
  | OneLine !Bool !Int
  | KindEq !Bool !Int ![Text]
  | -- | Directives, which always hold: @#set! key value@,
    -- @#make-range! name from to@ (a text object from one capture's start
    -- to another's end), @#offset! capture 0 start 0 end@ (columns moved).
    Property !Text !Text
  | MakeRange !Text !Int !Int
  | Offset !Int !Int !Int
  | -- | A predicate this provider does not evaluate: the match is dropped.
    Unsupported
  deriving stock (Show)

start :: Language -> IO (Maybe SyntaxSession)
start language = case grammarFor "tree-sitter" language of
  Nothing -> pure Nothing
  Just name -> do
    found <- findRuntime name
    case found of
      Nothing -> Nothing <$ logMsg ("tree-sitter: no grammar " <> T.unpack name)
      Just runtime ->
        loadGrammar runtime name (langName language) >>= \case
          Left e -> Nothing <$ logMsg ("tree-sitter: " <> T.unpack e)
          Right (grammar, other) -> Just <$> newSession grammar other

-- | The directory with the grammar's shared object. Only grammars built
-- for him are loaded (@$HIM_RUNTIME@ or @~/.config/him/runtime@, filled by
-- @him --grammar@, then a package's @/usr/lib/him/runtime@): prebuilt ones
-- from other editors may be miscompiled
-- (see "Him.GrammarBuild").
findRuntime :: Text -> IO (Maybe FilePath)
findRuntime name = do
  dirs <- ownRuntimeDirs
  firstWith dirs ("grammars" </> T.unpack name <> ".so")

firstWith :: [FilePath] -> FilePath -> IO (Maybe FilePath)
firstWith [] _ = pure Nothing
firstWith (d : ds) file = do
  ok <- doesFileExist (d </> file)
  if ok then pure (Just d) else firstWith ds file

-- | The grammar with its highlight query, and a way to read its other
-- queries (by file name: @textobjects.scm@, @indents.scm@).
loadGrammar :: FilePath -> Text -> Text -> IO (Either Text (Grammar, FilePath -> IO (Maybe Text)))
loadGrammar runtime name langDir = do
  loaded <- try @SomeException $ do
    dl <- dlopen (runtime </> "grammars" </> T.unpack name <> ".so") [RTLD_NOW, RTLD_LOCAL]
    sym <- dlsym dl ("tree_sitter_" <> map (\c -> if c == '-' then '_' else c) (T.unpack name))
    callLanguage sym
  case loaded of
    Left e -> pure (Left ("cannot load grammar " <> name <> ": " <> T.pack (show e)))
    Right lang -> do
      abi <- c_abi_version lang
      if abi < fst abiRange || abi > snd abiRange
        then pure (Left ("grammar " <> name <> " has ABI " <> T.pack (show abi)))
        else do
          -- The language's own query first, then the grammar's.
          dirs <- ownRuntimeDirs
          let search = nub (runtime : dirs)
              other file = readQuery (findQueryFile file search) langDir >>= maybe (readQuery (findQueryFile file search) name) (pure . Just)
          other "highlights.scm" >>= \case
            Nothing -> pure (Left ("no highlights.scm for " <> langDir))
            Just source -> fmap (,other) <$> compileQuery lang source

-- | A language's @highlights.scm@: from the first of these runtime
-- directories that has one, else the one built into him.
findQuery :: [FilePath] -> Text -> IO (Maybe Text)
findQuery = findQueryFile "highlights.scm"

-- | A language's query of a kind (its file name), found as 'findQuery'
-- finds highlights.
findQueryFile :: FilePath -> [FilePath] -> Text -> IO (Maybe Text)
findQueryFile name dirs lang =
  firstWith dirs file >>= \case
    Just d -> either (const Nothing) Just <$> try @IOException (TIO.readFile (d </> file))
    Nothing -> pure (Map.lookup lang embedded)
  where
    file = "queries" </> T.unpack lang </> name
    embedded = case name of
      "textobjects.scm" -> embeddedTextObjects
      "indents.scm" -> embeddedIndents
      _ -> embeddedQueries

-- | A language's query, with @; inherits: a,b@ lines replaced by those
-- languages' queries (as Helix does), each found by @find@.
readQuery :: (Text -> IO (Maybe Text)) -> Text -> IO (Maybe Text)
readQuery find = go []
  where
    go seen lang
      | lang `elem` seen = pure (Just "")
      | otherwise =
          find lang >>= \case
            Nothing -> pure Nothing
            Just t -> Just . T.unlines <$> mapM (expand (lang : seen)) (T.lines t)
    expand seen line = case T.stripPrefix "; inherits:" (T.strip line) of
      Just names -> T.unlines . map (fromMaybe "") <$> mapM (go seen . T.strip) (T.splitOn "," names)
      Nothing -> pure line

compileQuery :: Ptr TSLanguage -> Text -> IO (Either Text Grammar)
compileQuery lang source = do
  let bytes = encodeUtf8 source
  query <- unsafeUseAsCStringLen bytes $ \(ptr, len) ->
    alloca $ \offPtr -> alloca $ \typePtr -> do
      q <- c_query_new lang ptr (fromIntegral len) offPtr typePtr
      if q == nullPtr
        then do
          off <- peek offPtr
          kind <- peek typePtr
          pure (Left ("query error " <> T.pack (show kind) <> " at byte " <> T.pack (show off)))
        else pure (Right q)
  case query of
    Left e -> pure (Left e)
    Right q -> do
      -- Counts are unsigned: an empty range must not wrap around.
      captures <- fromIntegral <$> c_capture_count q
      names <- forM (takeWhile (< captures) [0 :: Int ..]) $ \i -> (i,) <$> withLength (c_capture_name q (fromIntegral i))
      patterns <- fromIntegral <$> c_pattern_count q
      preds <- forM (takeWhile (< patterns) [0 :: Int ..]) $ \p -> (p,) <$> predicatesOf q (fromIntegral p)
      pure (Right (Grammar lang q (IntMap.fromList names) (IntMap.fromList preds)))

-- | A C string with its length written through a pointer.
withLength :: (Ptr Word32 -> IO CString) -> IO Text
withLength f = alloca $ \lenPtr -> do
  s <- f lenPtr
  len <- peek lenPtr
  T.pack <$> peekCStringLen (s, fromIntegral len)

-- | A pattern's predicates. Steps are (type, value id) pairs of 32-bit
-- numbers: type 0 ends a predicate, 1 is a capture, 2 is a string.
predicatesOf :: Ptr TSQuery -> Word32 -> IO [Predicate]
predicatesOf q pattern = alloca $ \countPtr -> do
  steps <- c_predicates q pattern countPtr
  count <- peek countPtr
  raw <- forM (takeWhile (< fromIntegral count) [0 :: Int ..]) $ \i -> do
    kind <- peekByteOff steps (i * 8) :: IO Word32
    value <- peekByteOff steps (i * 8 + 4) :: IO Word32
    pure (kind, value)
  args <- forM raw $ \(kind, value) -> case kind of
    1 -> pure (Just (Left (fromIntegral value)))
    2 -> Just . Right <$> withLength (c_string_value q value)
    _ -> pure Nothing
  pure (map toPredicate (splitDone args))
  where
    splitDone xs = case break (== Nothing) xs of
      ([], []) -> []
      (p, rest) -> [[a | Just a <- p] | not (null p)] <> splitDone (drop 1 rest)
    toPredicate = \case
      [Right "set!", Right key, Right value] -> Property key value
      [Right "make-range!", Right name, Left from, Left to] -> MakeRange name from to
      Right op : Left cap : rest -> case (op, rest) of
        ("eq?", [arg]) -> Equal False cap arg
        ("not-eq?", [arg]) -> Equal True cap arg
        ("match?", [Right re]) -> regex False cap compileRegex re
        ("not-match?", [Right re]) -> regex True cap compileRegex re
        ("lua-match?", [Right re]) -> regex False cap compileLua re
        ("not-lua-match?", [Right re]) -> regex True cap compileLua re
        ("any-of?", strs) -> AnyOf False cap [s | Right s <- strs]
        ("not-any-of?", strs) -> AnyOf True cap [s | Right s <- strs]
        ("same-line?", [Left other]) -> SameLine False cap other
        ("not-same-line?", [Left other]) -> SameLine True cap other
        ("one-line?", []) -> OneLine False cap
        ("not-one-line?", []) -> OneLine True cap
        ("kind-eq?", strs) -> KindEq False cap [s | Right s <- strs]
        ("not-kind-eq?", strs) -> KindEq True cap [s | Right s <- strs]
        ("offset!", [Right "0", Right sc, Right "0", Right ec])
          | Just a <- readInt sc, Just b <- readInt ec -> Offset cap a b
        _ -> ignoredOr op
      Right op : _ -> ignoredOr op
      _ -> Unsupported
    regex neg cap compile re = either (const Unsupported) (Match neg cap) (compile re)
    readInt t = case T.uncons t of
      Just ('-', ds) | not (T.null ds), T.all (`elem` ['0' .. '9']) ds -> Just (negate (read (T.unpack ds)))
      _ | not (T.null t), T.all (`elem` ['0' .. '9']) t -> Just (read (T.unpack t))
      _ -> Nothing
    -- Directives (#set!, …) and Helix's local-variable checks (#is?,
    -- #is-not?) do not decide whether a capture is shown here.
    ignoredOr op
      | "!" `T.isSuffixOf` op || op `elem` ["is?", "is-not?"] = AnyOf True (-1) []
      | otherwise = Unsupported

-- | Per document: a parser, the current tree, and the text it was parsed
-- from (bytes, line start offsets, and the buffer for line texts).
newSession :: Grammar -> (FilePath -> IO (Maybe Text)) -> IO SyntaxSession
newSession grammar other = do
  parser <- c_parser_new
  _ <- c_parser_set_language parser (gLanguage grammar)
  cursor <- c_cursor_new
  state <- newIORef Nothing
  extras <- newExtras grammar other
  let update version buffer _changes = do
        current <- readIORef state
        when (fmap (\(v, _, _, _, _) -> v) current /= Just version) $ do
          let bytes = encodeUtf8 (Buffer.toText buffer)
              starts = lineStarts bytes
          tree <- unsafeUseAsCStringLen bytes $ \(ptr, len) -> c_parse parser ptr (fromIntegral len)
          mapM_ (\(_, _, _, _, old) -> when (old /= nullPtr) (c_tree_delete old)) current
          writeIORef state (Just (version, bytes, starts, buffer, tree))
      highlight from to =
        readIORef state >>= \case
          Just (_, bytes, starts, buffer, tree) | tree /= nullPtr -> highlightLines grammar (gSymbols extras) cursor tree (Text' bytes starts buffer) from to
          _ -> pure IntMap.empty
      -- A copy for the editor's thread: the session deletes its own tree
      -- at the next update.
      syntaxTree =
        readIORef state >>= \case
          Just (version, bytes, starts, buffer, tree) | tree /= nullPtr -> do
            copy <- newForeignPtr p_tree_delete =<< c_tree_copy tree
            pure (Just (makeTree extras version (Text' bytes starts buffer) copy))
          _ -> pure Nothing
      close = do
        readIORef state >>= mapM_ (\(_, _, _, _, tree) -> when (tree /= nullPtr) (c_tree_delete tree))
        c_cursor_delete cursor
        c_parser_delete parser
  pure (SyntaxSession update highlight syntaxTree close)

-- | Byte offset of each line's start.
lineStarts :: ByteString -> UArray Int Int
lineStarts bytes =
  let starts = 0 : map (+ 1) (BS.elemIndices 10 bytes)
   in listArray (0, length starts - 1) starts

-- | A version of the text: its bytes, where its lines start, and the
-- buffer (for line texts).
data Text' = Text' !ByteString !(UArray Int Int) !Buffer

-- | The byte offset of a position (clamped to the text).
byteOf :: Text' -> Pos -> Int
byteOf (Text' bytes starts buffer) (Pos l c)
  | l < 0 = 0
  | l > snd (bounds starts) = BS.length bytes
  | otherwise = min (BS.length bytes) (starts ! l + lengthWord8 (T.take (max 0 c) (Buffer.lineAt l buffer)))

-- | The line a byte offset is on.
rowOf :: Text' -> Int -> Int
rowOf (Text' _ starts _) b = go 0 (snd (bounds starts))
  where
    -- The last line starting at or before the byte.
    go lo hi
      | lo >= hi = lo
      | otherwise =
          let mid = (lo + hi + 1) `div` 2
           in if starts ! mid <= b then go mid hi else go lo (mid - 1)

-- | The position of a byte offset.
posOf :: Text' -> Int -> Pos
posOf t@(Text' _ starts buffer) b =
  let l = rowOf t b
      line = Buffer.lineAt l buffer
   in Pos l (T.length (takeWord8 (max 0 (min (lengthWord8 line) (b - starts ! l))) line))

-- | What a session's trees share: the grammar, the names of its node
-- kinds, its other queries (compiled when first used, on the editor's
-- thread), and a parser of the editor's own for 'stReparse'.
data Extras = Extras
  { exGrammar :: !Grammar
  , gSymbols :: !(IntMap Text)
  , exTextObjects :: !(IORef (Maybe (Maybe Grammar)))
  , exIndents :: !(IORef (Maybe (Maybe Grammar)))
  , exParser :: !(IORef (Maybe (ForeignPtr TSParser)))
  , exOther :: FilePath -> IO (Maybe Text)
  , exHasIndents :: !Bool
  }

newExtras :: Grammar -> (FilePath -> IO (Maybe Text)) -> IO Extras
newExtras grammar other = do
  let lang = gLanguage grammar
  count <- fromIntegral <$> c_symbol_count lang
  names <- forM (takeWhile (< count) [0 :: Int ..]) $ \i -> do
    name <- c_symbol_name lang (fromIntegral i)
    (i,) <$> if name == nullPtr then pure "" else decodeUtf8Lenient <$> BS.packCString name
  hasIndents <- isJust <$> other "indents.scm"
  Extras grammar (IntMap.fromList names) <$> newIORef Nothing <*> newIORef Nothing <*> newIORef Nothing <*> pure other <*> pure hasIndents

-- | A query of the language, compiled once ('Nothing' when it has none or
-- it does not compile).
otherQuery :: Extras -> (Extras -> IORef (Maybe (Maybe Grammar))) -> FilePath -> IO (Maybe Grammar)
otherQuery ex field file =
  readIORef (field ex) >>= \case
    Just q -> pure q
    Nothing -> do
      q <-
        exOther ex file >>= \case
          Nothing -> pure Nothing
          Just source ->
            compileQuery (gLanguage (exGrammar ex)) source >>= \case
              Left e -> Nothing <$ logMsg ("tree-sitter " <> file <> ": " <> T.unpack e)
              Right q -> pure (Just q)
      writeIORef (field ex) (Just q)
      pure q

-- | A tree for the editor (ADR syntax-tree).
makeTree :: Extras -> Int -> Text' -> ForeignPtr TSTree -> SyntaxTree
makeTree ex version text tree =
  SyntaxTree
    { stVersion = version
    , stAround = \from to -> withForeignPtr tree $ \t -> do
        let s = byteOf text from
            e = max s (byteOf text to)
        ws <- growing 1024 (\out cap -> c_chain t (fromIntegral s) (fromIntegral e) 1 1 out cap)
        pure (chainNodes ws)
    , stObjects = \name from to ->
        otherQuery ex exTextObjects "textobjects.scm" >>= \case
          Nothing -> pure []
          Just q -> withForeignPtr tree $ \t -> do
            let s = byteOf text from
                e = max (s + 1) (byteOf text to)
            captures <- withCursor (\cursor -> queryCaptures q cursor t s e)
            let found = concatMap (objectRanges q name) (keptMatches (context ex text Nothing) q captures)
            pure [(posOf text a, posOf text b) | (a, b) <- nub (sort found), a < b]
    , stIndents = exHasIndents ex
    , stIndent = \tabWidth at newLine ->
        otherQuery ex exIndents "indents.scm" >>= \case
          Nothing -> pure Nothing
          Just q -> withForeignPtr tree $ \t -> Just <$> indentFor ex q t text tabWidth at newLine
    , stReparse = \version' buffer -> do
        parser <-
          readIORef (exParser ex) >>= \case
            Just p -> pure p
            Nothing -> do
              p <- c_parser_new
              _ <- c_parser_set_language p (gLanguage (exGrammar ex))
              fp <- newForeignPtr p_parser_delete p
              fp <$ writeIORef (exParser ex) (Just fp)
        let bytes = encodeUtf8 (Buffer.toText buffer)
        new <- withForeignPtr parser $ \p -> unsafeUseAsCStringLen bytes $ \(ptr, len) -> c_parse p ptr (fromIntegral len)
        if new == nullPtr
          then pure (makeTree ex version text tree)
          else makeTree ex version' (Text' bytes (lineStarts bytes) buffer) <$> newForeignPtr p_tree_delete new
    }
  where
    chainNodes (_ : _ : sb : eb : _ : _ : _ : n : rest) =
      let (kids, rest') = splitAt (2 * fromIntegral n) rest
       in SyntaxNode (pos sb) (pos eb) (pairs kids) : chainNodes rest'
    chainNodes _ = []
    pairs (a : b : rest) = (pos a, pos b) : pairs rest
    pairs _ = []
    pos = posOf text . fromIntegral

-- | Call a C function that writes up to some number of words, with room
-- for more until they fit (it returns -1 when they do not).
growing :: Int -> (Ptr Word32 -> Word32 -> IO Int32) -> IO [Word32]
growing cap f = do
  result <- allocaArray cap $ \out -> do
    n <- f out (fromIntegral cap)
    if n < 0 then pure Nothing else Just <$> peekArray (fromIntegral n) out
  maybe (growing (cap * 4) f) pure result

withCursor :: (Ptr TSQueryCursor -> IO a) -> IO a
withCursor = bracket c_cursor_new c_cursor_delete

-- | The ranges (bytes) a match gives a text object of a kind: the captures
-- of that name together (a quantified capture, a parameter with its
-- comma), and @#make-range!@ ones.
objectRanges :: Grammar -> Text -> [Capture] -> [(Int, Int)]
objectRanges q name m =
  [(minimum (map fst named), maximum (map snd named)) | not (null named)]
    <> [(cStart a, cEnd b) | MakeRange n i j <- preds, n == name, a <- take 1 (withIndex i), b <- take 1 (withIndex j)]
  where
    preds = maybe [] (\c -> IntMap.findWithDefault [] (cPattern c) (gPredicates q)) (listToMaybe m)
    named = [offset c (cStart c, cEnd c) | c <- m, IntMap.lookup (cIndex c) (gCaptures q) == Just name]
    withIndex i = [c | c <- m, cIndex c == i]
    offset c (a, b) = case [(x, y) | Offset i x y <- preds, i == cIndex c] of
      (x, y) : _ | a + x <= b + y -> (a + x, b + y)
      _ -> (a, b)

data Capture = Capture
  { cMatch :: !Word32
  , cPattern :: !Int
  , cIndex :: !Int
  , cStart :: !Int
  , cEnd :: !Int
  , cStartRow :: !Int
  , cStartCol :: !Int
  , cEndRow :: !Int
  , cEndCol :: !Int
  , cSymbol :: !Int
  , cId :: !Word64
  }

-- | The captures of a query over the bytes @[start, end)@.
queryCaptures :: Grammar -> Ptr TSQueryCursor -> Ptr TSTree -> Int -> Int -> IO [Capture]
queryCaptures grammar cursor tree from to = records <$> growing (4096 * 12) query
  where
    query out cap = do
      n <- c_query cursor (gQuery grammar) tree (fromIntegral from) (fromIntegral to) out (cap `div` 12)
      pure (if n < 0 then n else n * 12)
    records (a : b : c : d : e : f : g : h : i : j : k : l : rest) =
      Capture a (fromIntegral b) (fromIntegral c) (fromIntegral d) (fromIntegral e) (fromIntegral f) (fromIntegral g) (fromIntegral h) (fromIntegral i) (fromIntegral j) (fromIntegral k .|. (fromIntegral l `shiftL` 32)) : records rest
    records _ = []

-- | What predicates need besides the captures: the text, the names of
-- node kinds, and (for indenting a new line) where the line break goes.
data Context = Context !Text' !(IntMap Text) !(Maybe Int)

context :: Extras -> Text' -> Maybe Int -> Context
context ex text = Context text (gSymbols ex)

-- | The matches (each its captures) whose predicates hold.
keptMatches :: Context -> Grammar -> [Capture] -> [[Capture]]
keptMatches ctx grammar captures =
  [cs | cs@(c : _) <- groupBy (\a b -> cMatch a == cMatch b) captures, all (holds ctx cs) (IntMap.findWithDefault [] (cPattern c) (gPredicates grammar))]

holds :: Context -> [Capture] -> Predicate -> Bool
holds (Context (Text' bytes _ _) symbols newLine) cs = \case
  Equal neg cap arg ->
    let left = textOf cap
        right = either textOf pure arg
     in (not (null left) && left == right) /= neg
  Match neg cap re -> all (\t -> matchesRegex re t /= neg) (textOf cap)
  AnyOf neg cap options
    | cap < 0 -> True
    | otherwise -> all (\t -> (t `elem` options) /= neg) (textOf cap)
  SameLine neg a b -> case (first a, first b) of
    (Just x, Just y) -> (startLine x == startLine y) /= neg
    _ -> False
  OneLine neg cap -> maybe False (\c -> (startLine c == endLine c) /= neg) (first cap)
  KindEq neg cap kinds -> maybe True (\c -> (IntMap.findWithDefault "" (cSymbol c) symbols `elem` kinds) /= neg) (first cap)
  Property _ _ -> True
  MakeRange {} -> True
  Offset {} -> True
  Unsupported -> False
  where
    nodeText c = decodeUtf8Lenient (BS.take (cEnd c - cStart c) (BS.drop (cStart c) bytes))
    textOf idx = [nodeText c | c <- cs, cIndex c == idx]
    first idx = listToMaybe [c | c <- cs, cIndex c == idx]
    -- Lines as they will be once the new line is in (Helix's rule).
    startLine c = cStartRow c + maybe 0 (\p -> if cStart c >= p then 1 else 0) newLine
    endLine c = cEndRow c + maybe 0 (\p -> if cEnd c > p then 1 else 0) newLine

highlightLines :: Grammar -> IntMap Text -> Ptr TSQueryCursor -> Ptr TSTree -> Text' -> Int -> Int -> IO (IntMap [LineSpan])
highlightLines grammar symbols cursor tree text@(Text' bytes starts buffer) from to = do
  captures <- queryCaptures grammar cursor tree startByte endByte
  let kept = concat (keptMatches (Context text symbols Nothing) grammar captures)
      named = [(c, name) | c <- kept, Just name <- [IntMap.lookup (cIndex c) (gCaptures grammar)], shown name]
      -- Inner (shorter) nodes win over the nodes around them; on the same
      -- node, the last matching pattern wins. That is Helix's rule ("the
      -- last matching pattern (and the innermost node) wins"), which its
      -- queries are written for: general fallbacks such as
      -- (identifier) @variable come first.
      ordered = sortOn (\(c, _) -> (cEnd c - cStart c, negate (cPattern c))) named
      pieces = IntMap.fromListWith (flip (<>)) [(row, [sp]) | (c, name) <- ordered, (row, sp) <- perLine c name]
  pure (IntMap.union (IntMap.map flatten pieces) (IntMap.fromList [(l, []) | l <- [from' .. to']]))
  where
    (_, lastLine) = bounds starts
    from' = max 0 (min from lastLine)
    to' = max from' (min to lastLine)
    startByte = starts ! from'
    endByte = if to' >= lastLine then BS.length bytes else starts ! (to' + 1)
    -- Captures that are not highlights.
    shown name = not ("_" `T.isPrefixOf` name) && name `notElem` ["spell", "nospell", "conceal", "none"] && not ("local." `T.isPrefixOf` name)
    -- (Only the window's rows: a capture can be a whole long comment.)
    perLine c name =
      [ (row, LineSpan s e name)
      | row <- [max from' (cStartRow c) .. min to' (cEndRow c)]
      , let line = Buffer.lineAt row buffer
            s = if row == cStartRow c then charCol line (cStartCol c) else 0
            e = if row == cEndRow c then charCol line (cEndCol c) else T.length line
      , s < e
      ]
    charCol line byteCol = T.length (takeWord8 (min byteCol (lengthWord8 line)) line)

-- * Indentation (ADR syntax-tree)
--
-- Helix's algorithm ("scope containment", @helix-core/src/indent.rs@), for
-- the indent queries it writes: the level of a line is the number of
-- @\@indent@ nodes around it that start on an earlier line (one per line
-- they start on), plus each @\@indent.always@, less an @\@outdent@ that
-- starts the line. A new line can first move into a node: one an
-- @\@extend@ capture lets grow to it, or the body a header opens
-- (@(#set! "scope" "header")@). @\@align@ is not done.

-- | A node: its id, start and end byte.
data INode = INode {inId :: !Word64, inStart :: !Int, inEnd :: !Int}

data IndentKind = KIndent | KIndentAlways | KOutdent | KOutdentAlways
  deriving stock (Eq)

indentFor :: Extras -> Grammar -> Ptr TSTree -> Text' -> Int -> Pos -> Bool -> IO SyntaxIndent
indentFor ex q tree text@(Text' _ _ buffer) tabWidth pos newLine = do
  let b = byteOf text pos
      line = posLine pos
  ws <- growing 1024 (\out cap -> c_indent_context tree (fromIntegral b) (if newLine then 1 else 0) out cap)
  let (around, rest1) = nodes ws
      (preceding, rest2) = nodes rest1
      body = case rest2 of
        1 : a : a' : s : e : p : p' : _ -> Just (INode (word a a') (fromIntegral s) (fromIntegral e), word p p')
        _ -> Nothing
      deepest = listToMaybe preceding
      lo = maybe b (\d -> inEnd d - 1) deepest
      hi = maybe (b + 1) (inEnd . fst) body
      newLineAt = if newLine then Just b else Nothing
  captures <- withCursor (\cursor -> queryCaptures q cursor tree lo hi)
  let matches = keptMatches (context ex text newLineAt) q captures
      header m = any isHeader (maybe [] (\c -> IntMap.findWithDefault [] (cPattern c) (gPredicates q)) (listToMaybe m))
      isHeader = \case
        Property "scope" "header" -> True
        _ -> False
      nameOf c = IntMap.lookup (cIndex c) (gCaptures q)
      indents :: Map Word64 [(IndentKind, Bool)]
      indents =
        Map.fromListWith (<>) $
          [ (cId c, [(k, header m)])
          | m <- matches
          , c <- m
          , Just k <- [nameOf c >>= (`lookup` [("indent", KIndent), ("indent.always", KIndentAlways), ("outdent", KOutdent), ("outdent.always", KOutdentAlways)])]
          ]
      extends = Map.fromListWith (<>) [(cId c, [n]) | m <- matches, c <- m, Just n <- [nameOf c], n `elem` ["extend", "extend.prevent-once"]]
      opaque = [(cStart c, cEnd c) | m <- matches, c <- m, nameOf c == Just "opaque"]
      -- Where the walk up starts.
      descended = case body of
        Just (n, parent) | any snd (Map.findWithDefault [] (inId n) indents) -> Just (n : dropWhile ((/= parent) . inId) (preceding <> around))
        _ -> Nothing
      (chain, grown) = maybe (extended preceding) (,False) descended
      -- Helix's extend_nodes: the first node before the position that an
      -- @extend lets grow to it (unless a prevent-once came first). The
      -- line is then inside it, and so inside the nodes around it (Helix's
      -- guide: the node's span grows over the lines after it).
      extended = go False
        where
          go _ [] = (around, False)
          go stop ns@(n : rest) =
            let caps = Map.findWithDefault [] (inId n) extends
                stop' = stop || "extend.prevent-once" `elem` caps
                captured = "extend" `elem` caps
                grows = captured && (rowOf text (inEnd n) == line || indentCols line > indentCols (rowOf text (inStart n)))
             in if captured && stop'
                  then go False rest
                  else if grows && not stop' then (ns <> around, True) else go stop' rest
      startLine n = rowOf text (inStart n) + (if newLine && inStart n >= b then 1 else 0)
      endLine n = max (if grown then target else 0) (rowOf text (inEnd n) + (if newLine && inEnd n > b then 1 else 0))
      target = line + (if newLine then 1 else 0)
      levels = walk [] 0 chain
      walk _ acc [] = acc
      walk counted acc (n : rest) = case Map.lookup (inId n) indents of
        Nothing -> walk counted acc rest
        Just defs ->
          let has k = any ((== k) . fst) defs
              nodeStart = startLine n
              opensAt = if any snd defs then maybe nodeStart startLine (listToMaybe rest) else nodeStart
              contains = opensAt < target && target <= endLine n
              opens = nodeStart == target
              indent = has KIndent && contains && opensAt `notElem` counted
              both = (has KIndent || has KIndentAlways) && (has KOutdent || has KOutdentAlways)
              delta
                | both = 0
                | otherwise =
                    sum
                      [ if indent then 1 else 0
                      , if has KIndentAlways && contains then 1 else 0
                      , if has KOutdent && opens then -1 else 0
                      , if has KOutdentAlways && opens then -1 else 0
                      ]
           in walk (if indent && not both then opensAt : counted else counted) (acc + delta) rest
  pure $
    if any (\(s, e) -> s <= b && b < e && rowOf text s < rowOf text b) opaque
      then IndentAsIs
      else IndentLevels levels
  where
    nodes (n : rest) =
      let (these, rest') = splitAt (4 * fromIntegral n) rest
       in (quads these, rest')
    nodes [] = ([], [])
    quads (a : a' : s : e : rest) = INode (word a a') (fromIntegral s) (fromIntegral e) : quads rest
    quads _ = []
    word lo hi = fromIntegral lo .|. (fromIntegral hi `shiftL` 32)
    -- The width of a line's indentation, in columns.
    indentCols l = foldl (\w c -> if c == '\t' then w + tabWidth - w `mod` max 1 tabWidth else w + 1) 0 (T.unpack (T.takeWhile (`elem` [' ', '\t']) (Buffer.lineAt l buffer)))
