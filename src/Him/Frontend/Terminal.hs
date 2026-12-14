-- | The terminal front end: raw mode on the alternate screen, keys decoded
-- from stdin, frames drawn as the escape sequences that change the previous
-- one into them.
module Him.Frontend.Terminal
  ( withTerminal
  , hasTrueColor
  ) where

import System.Environment (lookupEnv)
import Him.Frontend (Frontend (..), StartFrontend)
import Him.Render.Diff (diffFrames)
import Him.Terminal.Input (startInputReader)
import Him.Terminal.Output (writeOutput)
import Him.Terminal.Raw (withRawTerminal)
import Him.Terminal.Size (getWindowSize, onResize)
import Him.Event (Event (..))
import Him.Options (Options (..))

withTerminal :: StartFrontend
withTerminal options queue action = do
  trueColor <- hasTrueColor
  withRawTerminal $ \suspend -> do
    onResize (queue . pure . uncurry EvResize)
    startInputReader (optEscapeTimeout options) queue
    action
      Frontend
        { feSize = getWindowSize
        , fePresent = \previous frame -> writeOutput (diffFrames previous frame)
        , feSuspend = suspend
        , feSettings = const (pure ())
        , feTrueColor = trueColor
        }

-- | Whether the terminal says it shows 24-bit colour (@COLORTERM@).
hasTrueColor :: IO Bool
hasTrueColor = maybe False (`elem` ["truecolor", "24bit"]) <$> lookupEnv "COLORTERM"
