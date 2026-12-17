-- | The SDL front end's pure parts: keys and painted cells.
module Test.Gui (guiTests) where

import Data.Bits (shiftR, (.&.))
import Data.IntMap.Strict qualified as IntMap
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Him.Frontend.Cells
import Him.Frontend.SdlKeys
import Him.Key (Key, parseKey, parseKeys)
import Him.Render.Frame (Cell (..))
import Him.Style
import Him.Theme (ansiPalette)
import Test.Harness
import Test.Util (themeFile)

guiTests :: [Test]
guiTests =
  [ test "keys survive the trip through SDL's events" $
      let ks = keys "a A 1 é space ret esc tab S-tab backspace del left C-a A-k A-K C-ret F5 S-up < - . ,"
       in assertEqual ks (concatMap feed ks)
  , test "AltGr types what the layout makes (a Nordic @)" $
      -- AltGr+2 on a Nordic layout: SDL reports RAlt with the '2' key, then the text "@".
      assertEqual [key "@"] (feedAll [SdlKeyDown 50 0x200, SdlText '@'])
  , test "a text event repeating a key-down is dropped, others are not" $
      assertEqual [key "C-a", key "x"] (feedAll [SdlKeyDown 97 0x40, SdlText 'a', SdlText 'x'])
  , test "Ctrl with Shift on a letter is C-a (as in a terminal); Shift on esc is dropped" $
      assertEqual [key "C-a", key "esc"] (feedAll [SdlKeyDown 97 0x41, SdlKeyDown 27 1])
  , test "a plain cell takes the frame's colours" $
      assertEqual (PaintedCell 0x61 0xaaaaaa 0x111111 0xaaaaaa 0) (paint defaultStyle 'a')
  , test "reverse swaps the colours, dim blends the text toward the background" $
      assertEqual
        ((0x111111, 0xaaaaaa), 0x5d5d5d)
        ((\c -> (pcFg c, pcBg c)) (paint defaultStyle {styleReverse = True} 'a'), pcFg (paint defaultStyle {styleDim = True} 'a'))
  , test "flags: bold, italic, strike, a curly underline in its own colour" $
      let c = paint defaultStyle {styleBold = True, styleItalic = True, styleStrike = True, styleUnderline = UnderlineCurl, styleUnderlineColor = Rgb 255 0 0} 'a'
       in assertEqual
            (True, True, True, fromEnum UnderlineCurl, 0xff0000)
            (has flagBold c, has flagItalic c, has flagStrike c, fromIntegral (pcFlags c `shiftR` underlineShift .&. 7), pcUnderline c)
  , test "the sixteen colours are the theme's palette's (a bright one falls back to its plain one)" $
      assertEqual
        [(1, Rgb 255 0 0), (9, Rgb 255 0 0), (12, Rgb 0 0 255)]
        (ansiPalette (themeFile "[palette]\nred = \"#ff0000\"\nlight-blue = \"#0000ff\"\ngreen = \"green\"\nfoo = \"#123456\"\n"))
  , test "a basic colour is painted as the theme gives it, else as xterm's" $
      let painted st = pcFg (paintCell (Defaults 0xaaaaaa 0x111111 (IntMap.fromList [(1, 0xff5555)])) (Cell 'a' (packStyle st)))
       in assertEqual [0xff5555, 0xff5555, 0x00cd00] (map painted [defaultStyle {styleFg = Ansi 1}, defaultStyle {styleFg = Indexed 1}, defaultStyle {styleFg = Ansi 2}])
  , test "the cell after a wide character is marked" $
      assertEqual True (has flagContinuation (paint defaultStyle '\0'))
  ]
  where
    keys :: Text -> [Key]
    keys = fromMaybe (error "bad keys") . parseKeys
    key = fromMaybe (error "bad key") . parseKey
    feed k = feedAll (sdlInputsFor k)
    feedAll = go False
      where
        go _ [] = []
        go r (i : is) = let (r', k) = translate r i in maybe id (:) k (go r' is)
    paint s c = paintCell (Defaults 0xaaaaaa 0x111111 mempty) (Cell c (packStyle s))
    has f c = pcFlags c .&. f /= 0
