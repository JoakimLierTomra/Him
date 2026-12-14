-- | Everything the main loop reacts to.
module Him.Event
  ( Event (..)
  ) where

import Data.Text (Text)
import Him.Effect (JobResult)
import Him.Key (Key)

data Event
  = -- | A decoded key press.
    EvKey Key
  | -- | Text pasted into the terminal (bracketed paste), line breaks as
    -- @\\n@. It is inserted as it is, not typed key by key.
    EvPaste Text
  | -- | The terminal was resized to @rows cols@.
    EvResize Int Int
  | -- | About a second has passed: time to look for files changed on
    -- disk.
    EvTick
  | -- | The window was asked to close (a GUI's close button): quit, as
    -- @:quit-all@ does.
    EvClose
  | -- | A background job reported back ("Him.Runtime").
    EvJob JobResult
  deriving stock (Eq, Show)
