-- | How text looks, apart from any front end: colours, underlines, a
-- style and laying one over another, styles packed for frames, and cursor
-- shapes. The terminal encodes them as escape sequences
-- ("Him.Terminal.Ansi"); another front end maps them to its own (ADR
-- ui-layering).
module Him.Style
  ( Color (..)
  , colorRgb
  , Underline (..)
  , Style (..)
  , defaultStyle
  , patchStyle
  , PackedStyle
  , packStyle
  , unpackStyle
  , packedDefault
  , CursorShape (..)
  ) where

import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import Data.Word (Word32, Word64)

data Color
  = DefaultColor
  | -- | One of the 16 basic colours, 0-15.
    Ansi !Int
  | -- | 256-colour palette index.
    Indexed !Int
  | Rgb !Int !Int !Int
  deriving stock (Eq, Show)

-- | How text is underlined. Terminals that do not know the styled kinds
-- (curly, dotted, …) draw a plain line or none.
data Underline = NoUnderline | UnderlineLine | UnderlineCurl | UnderlineDouble | UnderlineDotted | UnderlineDashed
  deriving stock (Eq, Show, Enum, Bounded)

data Style = Style
  { styleFg :: !Color
  , styleBg :: !Color
  , styleBold :: !Bool
  , styleItalic :: !Bool
  , styleUnderline :: !Underline
  , styleUnderlineColor :: !Color
  , styleReverse :: !Bool
  , styleDim :: !Bool
  , styleStrike :: !Bool
  }
  deriving stock (Eq, Show)

defaultStyle :: Style
defaultStyle = Style DefaultColor DefaultColor False False NoUnderline DefaultColor False False False

-- | The second style laid over the first: its colours where it has them,
-- and the modifiers of both (Helix's @Style::patch@). A selection over
-- highlighted text keeps the text's colour when it only sets a background.
patchStyle :: Style -> Style -> Style
patchStyle under over =
  Style
    { styleFg = pick styleFg
    , styleBg = pick styleBg
    , styleBold = flag styleBold
    , styleItalic = flag styleItalic
    , styleUnderline = if styleUnderline over == NoUnderline then styleUnderline under else styleUnderline over
    , styleUnderlineColor = pick styleUnderlineColor
    , styleReverse = flag styleReverse
    , styleDim = flag styleDim
    , styleStrike = flag styleStrike
    }
  where
    pick f = if f over == DefaultColor then f under else f over
    flag f = f under || f over

-- | A colour's red, green and blue (xterm's palette for the indexed ones);
-- 'Nothing' for the terminal's default.
colorRgb :: Color -> Maybe (Int, Int, Int)
colorRgb = \case
  DefaultColor -> Nothing
  Rgb r g b -> Just (r, g, b)
  Ansi n -> Just (basic n)
  Indexed n
    | n < 16 -> Just (basic n)
    | n < 232 ->
        let i = n - 16
            level v = if v == 0 then 0 else 55 + 40 * v
         in Just (level (i `div` 36), level (i `div` 6 `mod` 6), level (i `mod` 6))
    | otherwise -> let v = 8 + 10 * (n - 232) in Just (v, v, v)
  where
    basic n = case n `mod` 16 of
      0 -> (0, 0, 0)
      1 -> (205, 0, 0)
      2 -> (0, 205, 0)
      3 -> (205, 205, 0)
      4 -> (0, 0, 238)
      5 -> (205, 0, 205)
      6 -> (0, 205, 205)
      7 -> (229, 229, 229)
      8 -> (127, 127, 127)
      9 -> (255, 0, 0)
      10 -> (0, 255, 0)
      11 -> (255, 255, 0)
      12 -> (92, 92, 255)
      13 -> (255, 0, 255)
      14 -> (0, 255, 255)
      _ -> (255, 255, 255)

-- | A 'Style' packed into two machine words, for frames. The first holds
-- the two 26-bit colours (2-bit tag, 24-bit payload), five flags and the
-- underline kind; the second the underline colour. Cells hold it unpacked,
-- so comparing two cells is a few word comparisons instead of walking a
-- record of boxed fields.
data PackedStyle = PackedStyle {-# UNPACK #-} !Word64 {-# UNPACK #-} !Word32
  deriving stock (Eq, Ord)

instance Show PackedStyle where
  show = show . unpackStyle

packStyle :: Style -> PackedStyle
packStyle (Style fg bg b i u uc r d x) =
  PackedStyle
    ( packColor fg
        .|. (packColor bg `shiftL` 26)
        .|. flag b 52
        .|. flag i 53
        .|. flag r 54
        .|. flag d 55
        .|. flag x 56
        .|. (fromIntegral (fromEnum u) `shiftL` 57)
    )
    (fromIntegral (packColor uc))
  where
    flag on bit = if on then 1 `shiftL` bit else 0

unpackStyle :: PackedStyle -> Style
unpackStyle (PackedStyle w uc) =
  Style
    (unpackColor w)
    (unpackColor (w `shiftR` 26))
    (bit 52)
    (bit 53)
    (toEnum (fromIntegral ((w `shiftR` 57) .&. 7)))
    (unpackColor (fromIntegral uc))
    (bit 54)
    (bit 55)
    (bit 56)
  where
    bit n = (w `shiftR` n) .&. 1 == 1

packedDefault :: PackedStyle
packedDefault = packStyle defaultStyle

packColor :: Color -> Word64
packColor = \case
  DefaultColor -> 0
  Ansi n -> 1 `shiftL` 24 .|. fromIntegral (n .&. 0xff)
  Indexed n -> 2 `shiftL` 24 .|. fromIntegral (n .&. 0xff)
  Rgb r g b -> 3 `shiftL` 24 .|. fromIntegral (r .&. 0xff) `shiftL` 16 .|. fromIntegral (g .&. 0xff) `shiftL` 8 .|. fromIntegral (b .&. 0xff)

unpackColor :: Word64 -> Color
unpackColor w = case (w `shiftR` 24) .&. 3 of
  0 -> DefaultColor
  1 -> Ansi (fromIntegral (w .&. 0xff))
  2 -> Indexed (fromIntegral (w .&. 0xff))
  _ -> Rgb (fromIntegral ((w `shiftR` 16) .&. 0xff)) (fromIntegral ((w `shiftR` 8) .&. 0xff)) (fromIntegral (w .&. 0xff))

data CursorShape = CursorBlock | CursorBar | CursorUnderline
  deriving stock (Eq, Show)
