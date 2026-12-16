-- | Finding and reading themes, following @inherits@: files in
-- 'Him.Paths.themeDirs' first, then the themes built into him (Helix's,
-- 'Him.Embedded.embeddedThemes'). The built-in theme @default@ is him's own;
-- a file of that name replaces it.
module Him.Theme.Load
  ( loadTheme
  , loadThemeFrom
  , themeNames
  , themeNamesIn
  , hasTrueColor
  ) where

import Control.Exception (IOException, try)
import Data.List (nub, sort)
import Data.Maybe (isNothing)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.IO qualified as TIO
import Him.Embedded (embeddedThemes)
import Him.Paths (themeDirs)
import Him.Render.Theme (Theme, defaultTheme, fromScopes)
import Him.Theme
import System.Directory (doesFileExist, listDirectory)
import System.Environment (lookupEnv)
import System.FilePath (dropExtension, takeExtension, (</>))

-- | Does the terminal say it shows 24-bit colour (@$COLORTERM@)? Otherwise
-- themes are reduced to the 256-colour palette.
hasTrueColor :: IO Bool
hasTrueColor = maybe False (`elem` ["truecolor", "24bit"]) <$> lookupEnv "COLORTERM"

-- | A theme by name, with warnings about what in it was skipped.
loadTheme :: Bool -> Text -> IO (Either Text (Theme, [Text]))
loadTheme trueColor name = themeDirs >>= \dirs -> loadThemeFrom dirs trueColor name

-- | 'loadTheme' with the directories given.
loadThemeFrom :: [FilePath] -> Bool -> Text -> IO (Either Text (Theme, [Text]))
loadThemeFrom dirs trueColor name = do
  -- The built-in theme is parsed once ('defaultTheme'), unless a file
  -- replaces it.
  own <- if name == "default" then find 0 name else pure Nothing
  -- (Its colours are palette indexes, so it needs no 256-colour fallback.)
  if name == "default" && isNothing own
    then pure (Right (defaultTheme, []))
    else load
  where
    load =
      chain (0 :: Int) 0 name >>= \case
        Left e -> pure (Left e)
        Right tf ->
          let (scopes, warnings) = resolveTheme tf
              scopes' = if trueColor then scopes else Map.map downsample scopes
           in pure (Right (fromScopes name scopes', warnings))
    -- The theme and its ancestors, merged. A theme inheriting its own name
    -- (a user's tweak of a Helix theme) gets the next one found.
    chain depth from n
      | depth > 10 = pure (Left ("theme " <> name <> ": inherits too deep (a loop?)"))
      | otherwise =
          find from n >>= \case
            Nothing
              | n == "default" -> pure (parseThemeFile defaultThemeText)
              | otherwise -> pure (Left ("no theme named " <> n))
            Just (i, origin, read') ->
              read' >>= \case
                Left e -> pure (Left e)
                Right src -> case parseThemeFile src of
                  Left e -> pure (Left (origin <> ": " <> e))
                  Right tf -> case tfInherits tf of
                    Nothing -> pure (Right tf)
                    Just parent -> fmap (`mergeThemeFiles` tf) <$> chain (depth + 1) (if parent == n then i + 1 else 0) parent
    -- The first source from the @from@th on with the theme: a directory's
    -- file, or after the directories the built-in one.
    find from n = do
      let files = [(i, d </> T.unpack n <> ".toml") | (i, d) <- drop from (zip [0 :: Int ..] dirs)]
      found <- traverse (\(i, p) -> (\ok -> (i, p, ok)) <$> doesFileExist p) files
      pure $ case [(i, p) | (i, p, True) <- found] of
        (i, p) : _ -> Just (i, T.pack p, either (Left . T.pack . show) Right <$> try @IOException (TIO.readFile p))
        []
          | from <= length dirs, Just src <- Map.lookup n embeddedThemes -> Just (length dirs, "built-in theme " <> n, pure (Right src))
          | otherwise -> Nothing

-- | Every theme there is, for completion.
themeNames :: IO [Text]
themeNames = themeNamesIn =<< themeDirs

-- | 'themeNames' with the directories given.
themeNamesIn :: [FilePath] -> IO [Text]
themeNamesIn dirs = do
  names <- concat <$> traverse (\d -> either (const []) id <$> try @IOException (listDirectory d)) dirs
  pure (sort (nub ("default" : Map.keys embeddedThemes <> [T.pack (dropExtension f) | f <- names, takeExtension f == ".toml"])))
