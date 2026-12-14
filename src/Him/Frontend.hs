-- | What the main loop ("Him.App") needs from a front end, so that the
-- terminal is one front end among possible others (a GUI drawing the same
-- cell grid, say; ADR ui-layering).
--
-- A front end is started with a way to queue 'Event's (keys, a new size)
-- and hands back a 'Frontend'. Everything else (handling events, laying
-- out and rendering 'Frame's) is shared.
module Him.Frontend
  ( Frontend (..)
  , StartFrontend
  ) where

import Him.Event (Event)
import Him.Options (Options)
import Him.Render.Frame (Frame)

data Frontend = Frontend
  { feSize :: IO (Maybe (Int, Int))
  -- ^ The size in cells (rows, columns), if it can be told.
  , fePresent :: Maybe Frame -> Frame -> IO ()
  -- ^ Show a frame. The previous one is given, if what is shown still
  -- matches it, so only the difference need be drawn; 'Nothing' asks for
  -- everything (after a suspend, or a change of colours).
  , feSuspend :: IO ()
  -- ^ Ctrl-Z: give control back (a terminal's shell) until continued.
  -- A front end that cannot suspend does nothing.
  , feSettings :: Options -> IO ()
  -- ^ The settings as they are now, before each frame: a front end may
  -- follow some (him-gui's font). It should do nothing when they did not
  -- change.
  , feTrueColor :: Bool
  -- ^ Whether 24-bit colours can be shown (otherwise themes use the
  -- 256-colour palette).
  }

-- | Start a front end and run the action with it; the front end is shut
-- down afterwards, also on an exception. The arguments are the settings
-- (as the config file had them at startup) and where
-- to queue the events it reads (a burst of them at once, so they are
-- handled before one render).
type StartFrontend = forall a. Options -> ([Event] -> IO ()) -> (Frontend -> IO a) -> IO a
