module Main (main) where

import Him.Frontend.Sdl (withSdl)
import Him.Main (himMainOn)

main :: IO ()
main = himMainOn withSdl []
