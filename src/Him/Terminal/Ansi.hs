-- | Pure builders for the ANSI / xterm escape sequences the editor uses
-- (the styles and colours they encode are "Him.Style").
-- Coordinates are 0-based; the conversion to the terminal's 1-based
-- coordinates happens here.
module Him.Terminal.Ansi
  ( moveCursor
  , clearScreen
  , clearToEndOfLine
  , setScrollRegion
  , resetScrollRegion
  , scrollUp
  , scrollDown
  , hideCursor
  , showCursor
  , setDefaultColors
  , resetDefaultColors
  , cursorShape
  , sgr
  , sgrPacked
  ) where

import Data.ByteString.Builder (Builder, intDec, word8HexFixed)
import Him.Style

csi :: Builder
csi = "\ESC["

-- | Move the cursor to @(row, col)@, both 0-based.
moveCursor :: Int -> Int -> Builder
moveCursor row col = csi <> intDec (row + 1) <> ";" <> intDec (col + 1) <> "H"

clearScreen :: Builder
clearScreen = csi <> "2J"

clearToEndOfLine :: Builder
clearToEndOfLine = csi <> "K"

-- | DECSTBM: scrolling affects rows @[top, top + height)@ only (0-based).
setScrollRegion :: Int -> Int -> Builder
setScrollRegion top height = csi <> intDec (top + 1) <> ";" <> intDec (top + height) <> "r"

-- | Back to the whole screen (this also moves the cursor home).
resetScrollRegion :: Builder
resetScrollRegion = csi <> "r"

-- | SU / SD: move the scroll region's contents up / down by n rows; the rows
-- that come in are blank.
scrollUp, scrollDown :: Int -> Builder
scrollUp n = csi <> intDec n <> "S"
scrollDown n = csi <> intDec n <> "T"

hideCursor :: Builder
hideCursor = csi <> "?25l"

showCursor :: Builder
showCursor = csi <> "?25h"

-- | OSC 10 / 11: the terminal's default foreground and background, which
-- cells in the default style (and cleared areas) show. 'DefaultColor'
-- restores the terminal's own (OSC 110 / 111). Terminals that do not know
-- them ignore them.
setDefaultColors :: Color -> Color -> Builder
setDefaultColors fg bg = osc 10 fg <> osc 11 bg
  where
    osc :: Int -> Color -> Builder
    osc n c = case colorRgb c of
      Nothing -> "\ESC]" <> intDec (100 + n) <> "\ESC\\"
      Just (r, g, b) -> "\ESC]" <> intDec n <> ";rgb:" <> hex r <> "/" <> hex g <> "/" <> hex b <> "\ESC\\"
    hex v = word8HexFixed (fromIntegral v)

resetDefaultColors :: Builder
resetDefaultColors = setDefaultColors DefaultColor DefaultColor

-- | DECSCUSR, steady (non-blinking) variants.
cursorShape :: CursorShape -> Builder
cursorShape = \case
  CursorBlock -> csi <> "2 q"
  CursorUnderline -> csi <> "4 q"
  CursorBar -> csi <> "6 q"

-- | Select Graphic Rendition: reset, then apply the whole style. Emitting
-- the full style each time keeps the output independent of prior state.
sgr :: Style -> Builder
sgr s =
  csi
    <> "0"
    <> color 30 90 38 (styleFg s)
    <> color 40 100 48 (styleBg s)
    <> flag styleBold "1"
    <> flag styleDim "2"
    <> flag styleItalic "3"
    <> underline (styleUnderline s)
    <> flag styleReverse "7"
    <> flag styleStrike "9"
    <> (if styleUnderline s == NoUnderline then mempty else extendedOnly 58 (styleUnderlineColor s))
    <> "m"
  where
    flag f code = if f s then ";" <> code else mempty
    -- The styled kinds use the colon form (4:3), which terminals that do
    -- not know it ignore.
    underline = \case
      NoUnderline -> mempty
      UnderlineLine -> ";4"
      UnderlineDouble -> ";4:2"
      UnderlineCurl -> ";4:3"
      UnderlineDotted -> ";4:4"
      UnderlineDashed -> ";4:5"
    color :: Int -> Int -> Int -> Color -> Builder
    color base brightBase extended = \case
      DefaultColor -> mempty
      Ansi n
        | n < 8 -> ";" <> intDec (base + n)
        | otherwise -> ";" <> intDec (brightBase + n - 8)
      c -> extendedOnly extended c
    -- The underline colour (58) has only the extended forms.
    extendedOnly :: Int -> Color -> Builder
    extendedOnly extended = \case
      DefaultColor -> mempty
      Ansi n -> ";" <> intDec extended <> ";5;" <> intDec n
      Indexed n -> ";" <> intDec extended <> ";5;" <> intDec n
      Rgb r g b -> ";" <> intDec extended <> ";2;" <> intDec r <> ";" <> intDec g <> ";" <> intDec b

sgrPacked :: PackedStyle -> Builder
sgrPacked = sgr . unpackStyle
