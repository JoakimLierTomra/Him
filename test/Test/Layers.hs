-- | The layering of him's modules (ADR ui-layering), checked on the
-- sources: the editor core knows nothing of rendering or of a front end,
-- and only the terminal front end knows the terminal.
module Test.Layers
  ( layerTests
  ) where

import Data.List (intercalate, isPrefixOf, isSuffixOf, sort)
import Data.Maybe (mapMaybe)
import System.Directory (doesDirectoryExist, listDirectory)
import System.FilePath (dropExtension, makeRelative, splitDirectories, (</>))
import Test.Harness

layerTests :: IO [Test]
layerTests = do
  modules <- traverse withImports =<< sources "src"
  let core = [(m, is) | (m, is) <- modules, not (ui m)]
      violations rule = [m <> " imports " <> i | (m, is) <- modules, i <- is, rule m i]
  pure
    [ test "the sources are found" (assertEqual True (length core > 50 && length modules > length core))
    , test "the core imports no rendering, front end or terminal module" $
        assertEqual [] (violations (\m i -> not (ui m) && ui i))
    , test "only the terminal front end imports Him.Terminal.*" $
        assertEqual [] (violations (\m i -> terminal i && not (terminalSide m)))
    ]

-- | Rendering to a grid of cells, the main loop, and front ends.
ui :: String -> Bool
ui m =
  m `elem` ["Him.App", "Him.Main", "Him.Frontend", "Him.Render", "Him.Theme.Load"]
    || any (`isPrefixOf` m) ["Him.Frontend.", "Him.Render.", "Him.Terminal."]

terminal :: String -> Bool
terminal = ("Him.Terminal." `isPrefixOf`)

-- | The terminal front end, and the frame diff that writes escape sequences.
terminalSide :: String -> Bool
terminalSide m = terminal m || m `elem` ["Him.Frontend.Terminal", "Him.Render.Diff"]

-- | Every Haskell source under a directory, with its module name.
sources :: FilePath -> IO [(String, FilePath)]
sources root = sort <$> go root
  where
    go dir = concat <$> (traverse (entry . (dir </>)) =<< listDirectory dir)
    entry path = do
      isDir <- doesDirectoryExist path
      if isDir then go path else pure [(moduleName path, path) | ".hs" `isSuffixOf` path]
    moduleName = intercalate "." . splitDirectories . dropExtension . makeRelative root

-- | The him modules a source imports.
withImports :: (String, FilePath) -> IO (String, [String])
withImports (m, path) = do
  text <- readFile path
  length text `seq` pure (m, mapMaybe imported (lines text))
  where
    imported line = case filter (`notElem` ["qualified", "{-#", "SOURCE", "#-}"]) (words line) of
      "import" : name : _ | "Him." `isPrefixOf` name || name == "Him" -> Just (takeWhile (/= '(') name)
      _ -> Nothing
