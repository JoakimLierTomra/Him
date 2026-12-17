-- | The SDL front end ("him-gui", ADR sdl-frontend): a window that shows
-- the frames as cells, drawn by @cbits/gui.c@.
--
-- Two variables help test it without a display (with
-- @SDL_VIDEODRIVER=dummy@): @HIM_GUI_KEYS@ types keys into the window
-- once it is open (in the syntax of the config file, e.g.
-- @"i h i esc | : q ! ret"@), and at each @|@ the window is saved as a
-- BMP file named by @HIM_GUI_SCREENSHOT@ (@%d@ in the name counts them).
module Him.Frontend.Sdl
  ( withSdl
  ) where

import Control.Concurrent (forkIO, threadDelay)
import Control.Exception (finally)
import Control.Monad (forM_, unless, void, when)
import Data.Foldable (toList)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef, writeIORef)
import Data.Int (Int32)
import Data.Maybe (fromMaybe)
import Data.Bits ((.|.))
import Data.Sequence qualified as Seq
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Word (Word32, Word8)
import Foreign.C.String (CString, peekCString, withCString)
import Foreign.C.Types (CInt (..))
import Foreign.ForeignPtr (ForeignPtr, mallocForeignPtrArray, withForeignPtr)
import Foreign.Marshal.Alloc (alloca)
import Foreign.Marshal.Array (allocaArray, peekArray, withArray)
import Foreign.Ptr (Ptr, plusPtr)
import Foreign.Storable (peek, pokeElemOff)
import Him.Event (Event (..))
import Him.Frontend (Frontend (..), StartFrontend)
import Him.Frontend.Cells (Defaults (..), PaintedCell (..), flagImage, frameDefaults, paintCell)
import Him.Frontend.SdlKeys (SdlInput (..), sdlInputsFor, translate)
import Him.Key (parseKeys)
import Him.Options (Options (..))
import Him.Render.Frame (Frame (..), FrameImage (..), Rect (..))
import Him.Style (CursorShape (..))
import System.Environment (lookupEnv)
import System.Exit (die)
import Text.Printf (printf)

foreign import ccall safe "him_gui_start" c_start :: CString -> CInt -> IO CInt
foreign import ccall unsafe "him_gui_error" c_error :: IO CString
foreign import ccall safe "him_gui_stop" c_stop :: IO ()
foreign import ccall safe "him_gui_next_event" c_nextEvent :: Ptr Int32 -> IO CInt
foreign import ccall safe "him_gui_present" c_present :: CInt -> CInt -> Ptr Word32 -> Ptr Word8 -> CInt -> CInt -> CInt -> Word32 -> CInt -> Ptr Int32 -> CString -> IO ()
foreign import ccall safe "him_gui_set_font" c_setFont :: CString -> CInt -> IO ()
foreign import ccall safe "him_gui_size" c_size :: Ptr CInt -> Ptr CInt -> IO ()
foreign import ccall safe "him_gui_minimize" c_minimize :: IO ()
foreign import ccall safe "him_gui_screenshot" c_screenshot :: CString -> IO CInt
foreign import ccall safe "him_gui_inject_key" c_injectKey :: CInt -> CInt -> IO ()
foreign import ccall safe "him_gui_inject_text" c_injectText :: CString -> IO ()

withSdl :: StartFrontend
withSdl options queue action = do
  ok <- withCString (T.unpack (optGuiFont options)) $ \font -> c_start font (fromIntegral (optGuiFontSize options))
  when (ok /= 0) $ c_error >>= peekCString >>= die . ("him-gui: " <>)
  flip finally c_stop $ do
    void (forkIO (readEvents queue))
    testKeys
    buffer <- newIORef Nothing
    font <- newIORef (optGuiFont options, optGuiFontSize options)
    action
      Frontend
        { feSize = alloca $ \r -> alloca $ \c -> do
            c_size r c
            rows <- peek r
            cols <- peek c
            pure (Just (fromIntegral rows, fromIntegral cols))
        , fePresent = present buffer
        , feSuspend = c_minimize
        , feSettings = \o -> do
            let wanted = (optGuiFont o, optGuiFontSize o)
            had <- readIORef font
            when (wanted /= had) $ do
              writeIORef font wanted
              withCString (T.unpack (fst wanted)) (\f -> c_setFont f (fromIntegral (snd wanted)))
        , feTrueColor = True
        }

-- | The window's events, as the editor's.
readEvents :: ([Event] -> IO ()) -> IO ()
readEvents queue = allocaArray 3 $ \out -> do
  let loop repeated = do
        kind <- c_nextEvent out
        values <- map fromIntegral <$> peekArray 3 out
        let (a, b) = case values of
              [_, x, y] -> (x, y)
              _ -> (0, 0)
            key input = do
              let (repeated', k) = translate repeated input
              forM_ k (queue . pure . EvKey)
              loop repeated'
        case kind of
          1 -> key (SdlKeyDown a b)
          2 -> key (SdlText (toEnum a))
          3 -> queue [EvResize a b] >> loop False
          4 -> queue [EvClose] >> loop False
          _ -> pure ()
  loop False

-- | The cells of the last frame handed over, kept between frames so only
-- the rows that changed need be written.
type Buffer = IORef (Maybe (Int, Int, ForeignPtr Word32))

present :: Buffer -> Maybe Frame -> Frame -> IO ()
present buffer previous frame = do
  let rows = frameRows frame
      cols = frameCols frame
      defaults = frameDefaults frame
  cells <-
    readIORef buffer >>= \case
      Just (r, c, p) | r == rows, c == cols -> pure p
      _ -> do
        p <- mallocForeignPtrArray (max 1 (rows * cols * 5))
        writeIORef buffer (Just (rows, cols, p))
        pure p
  -- A new buffer is written whole: a previous frame of the same size
  -- means the old buffer is still there.
  let unchanged r = case previous of
        Just p
          | frameRows p == rows
          , frameCols p == cols
          , frameColors p == frameColors frame ->
              Seq.lookup r (frameCells p) == Seq.lookup r (frameCells frame)
        _ -> False
      -- Other images (or places) change which cells are an image's.
      sameImages = fmap frameImages previous == Just (frameImages frame)
      dirty = [not (sameImages && unchanged r) | r <- [0 .. rows - 1]]
      images = frameImages frame
      covered = Set.fromList (concatMap fiCovered images)
      isImage r c =
        any (\i -> let Rect top left h w = fiRect i in r >= top && r < top + h && c >= left && c < left + w) images
          && not (Set.member (r, c) covered)
  withForeignPtr cells $ \base -> do
    forM_ (zip3 [0 ..] (toList (frameCells frame)) dirty) $ \(r, row, isDirty) ->
      when isDirty $
        forM_ (zip [0 .. cols - 1] (toList row)) $ \(c, cell) -> do
          let PaintedCell ch fg bg ul painted = paintCell defaults cell
              flags = if isImage r c then painted .|. flagImage else painted
              at = base `plusPtr` ((r * cols + c) * 5 * 4)
          pokeElemOff at 0 ch
          pokeElemOff at 1 fg
          pokeElemOff at 2 bg
          pokeElemOff at 3 ul
          pokeElemOff at 4 flags
    allocaArray (max 1 rows) $ \flags -> do
      forM_ (zip [0 ..] dirty) $ \(r, d) -> pokeElemOff flags r (if d then 1 else 0 :: Word8)
      let (cr, cc) = fromMaybe (-1, -1) (frameCursor frame)
          shape = case frameCursorShape frame of
            CursorBlock -> 0
            CursorBar -> 1
            CursorUnderline -> 2
      withArray (concat [map fromIntegral [top, left, h, w] | FrameImage (Rect top left h w) _ _ <- images] <> [0]) $ \rects ->
        withCString (concatMap ((<> "\0") . fiFile) images) $ \paths ->
          c_present (fromIntegral rows) (fromIntegral cols) base flags (fromIntegral cr) (fromIntegral cc) shape (defBg defaults) (fromIntegral (length images)) rects paths

-- | @HIM_GUI_KEYS@ and @HIM_GUI_SCREENSHOT@ (see the module's header).
testKeys :: IO ()
testKeys =
  lookupEnv "HIM_GUI_KEYS" >>= \case
    Nothing -> pure ()
    Just spec -> do
      shot <- lookupEnv "HIM_GUI_SCREENSHOT"
      count <- newIORef (0 :: Int)
      void . forkIO $ do
        settle
        forM_ (zip [0 :: Int ..] (T.splitOn "|" (T.pack spec))) $ \(i, part) -> do
          when (i > 0) $ forM_ shot $ \pattern -> do
            n <- atomicModifyIORef' count (\n -> (n + 1, n))
            settle
            void (withCString (if '%' `elem` pattern then printf pattern n else pattern) c_screenshot)
          case parseKeys part of
            Nothing -> unless (T.null (T.strip part)) (die ("HIM_GUI_KEYS: cannot read " <> show part))
            Just keys -> forM_ keys $ \k -> do
              forM_ (sdlInputsFor k) $ \case
                SdlKeyDown sym mods -> c_injectKey (fromIntegral sym) (fromIntegral mods)
                SdlText c -> withCString [c] c_injectText
              threadDelay 20000
  where
    settle = threadDelay 300000
