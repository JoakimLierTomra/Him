{-# LANGUAGE TemplateHaskell #-}

-- | Splices that put files of @runtime/@ into the binary at compile time
-- (used by "Him.Embedded"; the stage restriction keeps them apart). Paths
-- are relative to the package, which is where GHC runs. Each file is a
-- dependency of the module, so editing one rebuilds it; a new directory
-- needs the module touched (@dev/sync-helix-runtime.py@ does that).
module Him.Embedded.TH
  ( embedText
  , embedQueries
  , embedThemes
  ) where

import Control.Monad (filterM)
import Data.ByteString qualified as BS
import Data.List (sort)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8Lenient)
import Language.Haskell.TH (Exp, Q, listE, litE, runIO, stringL, tupE)
import Language.Haskell.TH.Syntax (addDependentFile)
import System.Directory (doesFileExist, listDirectory)
import System.FilePath (dropExtension, takeExtension, (</>))

-- | A UTF-8 file as a 'String' literal.
embedText :: FilePath -> Q Exp
embedText path = do
  addDependentFile path
  litE . stringL =<< runIO (readUtf8 path)

-- | @[(language, query)]@ for each @DIR/LANG/FILE@ (@highlights.scm@,
-- @textobjects.scm@…), as 'String' literals.
embedQueries :: FilePath -> FilePath -> Q Exp
embedQueries dir name = do
  langs <- runIO (sort <$> (filterM (doesFileExist . file) =<< listDirectory dir))
  mapM_ (addDependentFile . file) langs
  listE [tupE [litE (stringL lang), litE . stringL =<< runIO (readUtf8 (file lang))] | lang <- langs]
  where
    file lang = dir </> lang </> name

-- | @[(name, theme file)]@ for each @DIR/NAME.toml@, as 'String' literals.
embedThemes :: FilePath -> Q Exp
embedThemes dir = do
  files <- runIO (sort . filter ((== ".toml") . takeExtension) <$> listDirectory dir)
  mapM_ (addDependentFile . (dir </>)) files
  listE [tupE [litE (stringL (dropExtension f)), litE . stringL =<< runIO (readUtf8 (dir </> f))] | f <- files]

readUtf8 :: FilePath -> IO String
readUtf8 path = T.unpack . decodeUtf8Lenient <$> BS.readFile path
