-- | A frame's cells for a front end that paints them itself (the SDL one):
-- styles resolved into colours and flags, so the painter needs to know
-- nothing about themes, palettes or reversed video.
module Him.Frontend.Cells
  ( PaintedCell (..)
  , paintCell
  , Defaults (..)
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
import Data.IntMap.Strict (IntMap)
import Data.IntMap.Strict qualified as IntMap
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

-- | What a frame's colours resolve against: the default foreground and
-- background, and the sixteen colours the theme gives (others are
-- xterm's).
data Defaults = Defaults
  { defFg :: !Word32
  , defBg :: !Word32
  , defAnsi :: !(IntMap Word32)
  }
  deriving stock (Eq, Show)

-- | The colours cells in the default style show: the theme's, or a dark
-- grey and a light one when the theme leaves them to the terminal.
frameDefaults :: Frame -> Defaults
frameDefaults f =
  let (fg, bg) = frameColors f
      ansi = IntMap.fromList [(n, rgbOr 0 c) | (n, c) <- framePalette f]
   in Defaults (rgbIn ansi 0xd8d8d8 fg) (rgbIn ansi 0x1e1e1e bg) ansi

-- | A cell, given the defaults.
paintCell :: Defaults -> Cell -> PaintedCell
paintCell (Defaults defFg' defBg' ansi) (Cell ch packed) =
  PaintedCell
    { pcChar = fromIntegral (ord ch)
    , pcFg = if styleDim s then blend fg bg else fg
    , pcBg = bg
    , pcUnderline = if styleUnderlineColor s == DefaultColor then fg else rgbOr' fg (styleUnderlineColor s)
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
      let fg0 = rgbOr' defFg' (styleFg s)
          bg0 = rgbOr' defBg' (styleBg s)
       in if styleReverse s then (bg0, fg0) else (fg0, bg0)
    flag f bit = if f s then bit else 0
    rgbOr' = rgbIn ansi

-- | A colour, the theme's sixteen first.
rgbIn :: IntMap Word32 -> Word32 -> Color -> Word32
rgbIn ansi fallback c = case c of
  Ansi n | Just v <- IntMap.lookup n ansi -> v
  Indexed n | Just v <- IntMap.lookup n ansi -> v
  _ -> rgbOr fallback c

rgbOr :: Word32 -> Color -> Word32
rgbOr fallback c = case colorRgb c of
  Nothing -> fallback
  Just (r, g, b) -> fromIntegral r `shiftL` 16 .|. fromIntegral g `shiftL` 8 .|. fromIntegral b

-- | Halfway between two colours (dim text).
blend :: Word32 -> Word32 -> Word32
blend a b = channel 16 .|. channel 8 .|. channel 0
  where
    channel n = (((a `shiftR` n .&. 0xff) + (b `shiftR` n .&. 0xff)) `div` 2) `shiftL` n
