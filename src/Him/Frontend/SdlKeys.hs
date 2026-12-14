-- | Keys from SDL's keyboard events, for the SDL front end ("him-gui"),
-- kept pure so they can be tested without a window.
--
-- SDL reports a key press twice: a key-down event (the key's code on the
-- layout, and the modifiers) and, for keys that type something, a text
-- event with the character the layout and its dead keys made. Printable
-- characters are taken from the text event, so every layout works, AltGr
-- included; key-down events give the keys that type nothing (@esc@, the
-- arrows, @F5@) and the ones held with Ctrl or (left) Alt. A text event
-- right after a key-down event that already gave a key is the same press,
-- and is dropped.
module Him.Frontend.SdlKeys
  ( SdlInput (..)
  , translate
  , sdlInputsFor
  ) where

import Data.Bits ((.&.), (.|.))
import Data.Char (chr, isAsciiUpper, isUpper, ord, toLower, toUpper)
import Data.Set qualified as Set
import Him.Key (Key (..), KeyCode (..), Modifier (..), plain, withMod)

-- | An SDL keyboard event: @SDL_KEYDOWN@ with the key's @SDL_Keycode@ and
-- @SDL_Keymod@, or one character of an @SDL_TEXTINPUT@.
data SdlInput = SdlKeyDown !Int !Int | SdlText !Char
  deriving stock (Eq, Show)

-- | The key an event gives, if any. The flag says whether the next text
-- event repeats the key just given (it is passed back in with that event).
translate :: Bool -> SdlInput -> (Bool, Maybe Key)
translate _ (SdlKeyDown sym mods) = maybe (False, Nothing) (\k -> (True, Just k)) (keyDown sym mods)
translate repeated (SdlText c)
  | repeated || c < ' ' || c == '\DEL' = (False, Nothing)
  | otherwise = (False, Just (plain (KChar c)))

keyDown :: Int -> Int -> Maybe Key
keyDown sym mods
  | Just code <- lookup sym specials =
      Just (Key code (Set.fromList ([Ctrl | ctrl] <> [Alt | alt] <> [Shift | shift, code `notElem` [KEnter, KEsc, KBackspace]])))
  | sym < 32 || sym >= 0x40000000 || altGr = Nothing
  | ctrl = Just (Key (KChar (toLower c)) (Set.fromList (Ctrl : [Alt | alt])))
  | alt = Just (alt' (if shift then toUpper c else c))
  | otherwise = Nothing
  where
    c = chr sym
    ctrl = mods .&. (modLCtrl .|. modRCtrl) /= 0
    -- AltGr (right Alt, or the "mode" key) picks characters: the text
    -- event has them.
    altGr = mods .&. (modRAlt .|. modMode) /= 0
    alt = mods .&. modLAlt /= 0 && not altGr
    shift = mods .&. (modLShift .|. modRShift) /= 0
    alt' = withMod Alt . plain . KChar

-- | The events SDL sends for a key, for injecting keys in tests: the
-- inverse of 'translate'.
sdlInputsFor :: Key -> [SdlInput]
sdlInputsFor (Key code mods) = case code of
  KChar c
    | Set.null (Set.delete Shift mods) -> [SdlKeyDown (symFor c) (shiftFor c), SdlText c]
    | otherwise -> [SdlKeyDown (symFor c) (bits .|. shiftFor c)]
  _ -> [SdlKeyDown sym bits | Just sym <- [lookup code [(k, s) | (s, k) <- specials]]]
  where
    bits = (if has Ctrl then modLCtrl else 0) .|. (if has Alt then modLAlt else 0) .|. (if has Shift then modLShift else 0)
    has m = m `Set.member` mods
    symFor c = if isAsciiUpper c then ord (toLower c) else ord c
    shiftFor c = if isUpper c then modLShift else 0

-- | @SDL_Keycode@s of the keys that type nothing.
specials :: [(Int, KeyCode)]
specials =
  [ (13, KEnter)
  , (0x40000058, KEnter) -- the keypad's
  , (27, KEsc)
  , (8, KBackspace)
  , (9, KTab)
  , (127, KDelete)
  , (0x4000004F, KRight)
  , (0x40000050, KLeft)
  , (0x40000051, KDown)
  , (0x40000052, KUp)
  , (0x4000004A, KHome)
  , (0x4000004D, KEnd)
  , (0x4000004B, KPageUp)
  , (0x4000004E, KPageDown)
  , (0x40000049, KInsert)
  ]
    <> [(0x4000003A + n - 1, KF n) | n <- [1 .. 12]]

modLShift, modRShift, modLCtrl, modRCtrl, modLAlt, modRAlt, modMode :: Int
modLShift = 0x1
modRShift = 0x2
modLCtrl = 0x40
modRCtrl = 0x80
modLAlt = 0x100
modRAlt = 0x200
modMode = 0x4000
