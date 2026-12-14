-- | Editing a one-line input with a cursor: the @:@ and search prompts and
-- a picker's query. Pure; "Him.Actions.LineInput" binds it to keys.
module Him.LineEdit
  ( LineEdit (..)
  , applyLineEdit
  , insertChar
  , scrollFor
  ) where

import Data.Char (isAlphaNum)
import Data.Text (Text)
import Data.Text qualified as T

data LineEdit
  = CharLeft
  | CharRight
  | WordLeft
  | WordRight
  | LineStart
  | LineEnd
  | DeleteBackward
  | DeleteForward
  | DeleteWordBackward
  | DeleteToEnd
  | DeleteToStart
  deriving stock (Eq, Show, Enum, Bounded)

-- | The text and cursor (a character index, @0..length@) after the edit.
applyLineEdit :: LineEdit -> (Text, Int) -> (Text, Int)
applyLineEdit e (t, c0) = case e of
  CharLeft -> (t, max 0 (c - 1))
  CharRight -> (t, min n (c + 1))
  WordLeft -> (t, wordLeft)
  WordRight -> (t, wordRight)
  LineStart -> (t, 0)
  LineEnd -> (t, n)
  DeleteBackward
    | c == 0 -> (t, c)
    | otherwise -> (T.take (c - 1) t <> after, c - 1)
  DeleteForward -> (before <> T.drop 1 after, c)
  DeleteWordBackward -> (T.take wordLeft t <> after, wordLeft)
  DeleteToEnd -> (before, c)
  DeleteToStart -> (after, 0)
  where
    n = T.length t
    c = max 0 (min n c0)
    (before, after) = T.splitAt c t
    -- A word is a run of letters and digits; anything else separates.
    wordLeft = T.length (T.dropWhileEnd isAlphaNum (T.dropWhileEnd (not . isAlphaNum) before))
    wordRight = c + T.length (T.takeWhile (not . isAlphaNum) after) + T.length (T.takeWhile isAlphaNum (T.dropWhile (not . isAlphaNum) after))

insertChar :: Char -> (Text, Int) -> (Text, Int)
insertChar ch (t, c0) =
  let c = max 0 (min (T.length t) c0)
      (before, after) = T.splitAt c t
   in (before <> T.singleton ch <> after, c + 1)

-- | The first column to show of a line in @width@ columns, so the cursor
-- (at column @cursor@) stays visible.
scrollFor :: Int -> Int -> Int
scrollFor width cursor = max 0 (cursor - width + 1)
