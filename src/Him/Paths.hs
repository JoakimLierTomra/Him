-- | Where him's files are: the config file, the user's themes, and the
-- runtime directories (grammars, queries, Helix's themes).
module Him.Paths
  ( configPath
  , ownRuntimeDirs
  , himRuntimeDir
  , themeDirs
  , themeNames
  , themeNamesIn
  , stateDir
  ) where

import Control.Exception (IOException, try)
import Data.List (nub, sort)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Him.Embedded (embeddedThemes)
import System.Directory (getHomeDirectory, listDirectory)
import System.Environment (lookupEnv)
import System.FilePath (dropExtension, takeDirectory, takeExtension, (</>))

-- | Where the config file is: @$HIM_CONFIG@, @$XDG_CONFIG_HOME/him/config.toml@
-- or @~/.config/him/config.toml@.
configPath :: IO FilePath
configPath =
  lookupEnv "HIM_CONFIG" >>= \case
    Just p | not (null p) -> pure p
    _ ->
      lookupEnv "XDG_CONFIG_HOME" >>= \case
        Just xdg | not (null xdg) -> pure (xdg </> "him" </> "config.toml")
        _ -> (</> ".config/him/config.toml") <$> getHomeDirectory

-- | Where him keeps what it remembers between runs (plugins' files):
-- @$HIM_STATE@, @$XDG_STATE_HOME/him@ or @~/.local/state/him@.
stateDir :: IO FilePath
stateDir =
  lookupEnv "HIM_STATE" >>= \case
    Just p | not (null p) -> pure p
    _ ->
      lookupEnv "XDG_STATE_HOME" >>= \case
        Just xdg | not (null xdg) -> pure (xdg </> "him")
        _ -> (</> ".local/state/him") <$> getHomeDirectory

-- | Where @him --grammar@ puts grammars: @$HIM_RUNTIME@ or
-- @~/.config/him/runtime@.
himRuntimeDir :: IO FilePath
himRuntimeDir =
  lookupEnv "HIM_RUNTIME" >>= \case
    Just p | not (null p) -> pure p
    _ -> (</> ".config/him/runtime") <$> getHomeDirectory

-- | The runtime directories with files made for him (grammars it built,
-- queries the user put there), in order: @$HIM_RUNTIME@, then him's own.
ownRuntimeDirs :: IO [FilePath]
ownRuntimeDirs = do
  env <- lookupEnv "HIM_RUNTIME"
  home <- either (const "") id <$> try @IOException getHomeDirectory
  pure (filter (not . null) (maybe [] pure env <> [home </> ".config/him/runtime" | not (null home)]))

-- | Where theme files are looked for, first match wins: @themes/@ next to
-- the config file, then him's runtime directories' @themes/@. The themes
-- built into him come after these ("Him.Theme.Load").
themeDirs :: IO [FilePath]
themeDirs = do
  config <- configPath
  runtime <- ownRuntimeDirs
  pure ((takeDirectory config </> "themes") : map (</> "themes") runtime)

-- | Every theme there is (the built-in @default@, Helix's built into him,
-- and the files in 'themeDirs'), for completion.
themeNames :: IO [Text]
themeNames = themeNamesIn =<< themeDirs

-- | 'themeNames' with the directories given.
themeNamesIn :: [FilePath] -> IO [Text]
themeNamesIn dirs = do
  names <- concat <$> traverse (\d -> either (const []) id <$> try @IOException (listDirectory d)) dirs
  pure (sort (nub ("default" : Map.keys embeddedThemes <> [T.pack (dropExtension f) | f <- names, takeExtension f == ".toml"])))
