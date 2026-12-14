-- | A frame's cells for a front end that paints them itself (the SDL one):
-- styles resolved into colours and flags, so the painter needs to know
-- nothing about themes, palettes or reversed video.
module Him.Frontend.Cells
  ( PaintedCell (..)
  , paintCell
  , frameDefaults
  , flagBold
  , flagItalic
  , flagStrike
  , flagContinuation
  , flagImage
  , underlineShift
  ) where

import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import Data.Char (ord)
import Data.Word (Word32)
import Him.Render.Frame (Cell (..), Frame (..), continuation)
import Him.Style

-- | A character, its foreground, background and underline colours as
-- @0xRRGGBB@, and flags.
data PaintedCell = PaintedCell
  { pcChar :: {-# UNPACK #-} !Word32
  , pcFg :: {-# UNPACK #-} !Word32
  , pcBg :: {-# UNPACK #-} !Word32
  , pcUnderline :: {-# UNPACK #-} !Word32
  , pcFlags :: {-# UNPACK #-} !Word32
  }
  deriving stock (Eq, Show)

flagBold, flagItalic, flagStrike, flagContinuation, flagImage :: Word32
flagBold = 1
flagItalic = 2
flagStrike = 4
-- | The right half of a wide character: only its background is painted.
flagContinuation = 8
-- | A cell of an image (ADR images), not covered by a popup: the painter
-- draws the image there instead of the text (set by the front end, from
-- 'frameImages').
flagImage = 128

-- | The underline's kind ('Underline' in order, 0 for none) is in the
-- flags' three bits from here.
underlineShift :: Int
underlineShift = 4

-- | The colours cells in the default style show: the theme's, or a dark
-- grey and a light one when the theme leaves them to the terminal.
frameDefaults :: Frame -> (Word32, Word32)
frameDefaults f =
  let (fg, bg) = frameColors f
   in (rgbOr 0xd8d8d8 fg, rgbOr 0x1e1e1e bg)

-- | A cell, given the default foreground and background.
paintCell :: (Word32, Word32) -> Cell -> PaintedCell
paintCell (defFg, defBg) (Cell ch packed) =
  PaintedCell
    { pcChar = fromIntegral (ord ch)
    , pcFg = if styleDim s then blend fg bg else fg
    , pcBg = bg
    , pcUnderline = if styleUnderlineColor s == DefaultColor then fg else rgbOr fg (styleUnderlineColor s)
    , pcFlags =
        flag styleBold flagBold
          .|. flag styleItalic flagItalic
          .|. flag styleStrike flagStrike
          .|. (if ch == continuation then flagContinuation else 0)
          .|. (fromIntegral (fromEnum (styleUnderline s)) `shiftL` underlineShift)
    }
  where
    s = unpackStyle packed
    (fg, bg) =
      let fg0 = rgbOr defFg (styleFg s)
          bg0 = rgbOr defBg (styleBg s)
       in if styleReverse s then (bg0, fg0) else (fg0, bg0)
    flag f bit = if f s then bit else 0

rgbOr :: Word32 -> Color -> Word32
rgbOr fallback c = case colorRgb c of
  Nothing -> fallback
  Just (r, g, b) -> fromIntegral r `shiftL` 16 .|. fromIntegral g `shiftL` 8 .|. fromIntegral b

-- | Halfway between two colours (dim text).
blend :: Word32 -> Word32 -> Word32
blend a b = channel 16 .|. channel 8 .|. channel 0
  where
    channel n = (((a `shiftR` n .&. 0xff) + (b `shiftR` n .&. 0xff)) `div` 2) `shiftL` n
