-- | Image files (a proof of concept for front ends that can show them,
-- ADR images): which files are images, and what can be told about one
-- from its header without decoding it. A front end that draws images
-- decodes them itself; the editor only knows where they are shown.
module Him.Image
  ( ImageInfo (..)
  , imageFormat
  , imageDimensions
  , describeImage
  ) where

import Data.Bits (shiftL, (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.Char (toLower)
import Data.Text (Text)
import Data.Text qualified as T
import System.FilePath (takeExtension)

data ImageInfo = ImageInfo
  { imgFile :: !FilePath
  -- ^ The file, as an absolute path (a front end reads it).
  , imgFormat :: !Text
  , imgDimensions :: !(Maybe (Int, Int))
  -- ^ Width and height in pixels, if the header told them.
  , imgBytes :: !Integer
  }
  deriving stock (Eq, Show)

-- | The format of an image file, by its extension: the formats him-gui can
-- decode.
imageFormat :: FilePath -> Maybe Text
imageFormat path = lookup (map toLower (drop 1 (takeExtension path))) formats
  where
    formats =
      [ ("png", "PNG")
      , ("jpg", "JPEG")
      , ("jpeg", "JPEG")
      , ("gif", "GIF")
      , ("bmp", "BMP")
      , ("tga", "TGA")
      , ("psd", "PSD")
      , ("ppm", "PPM")
      , ("pgm", "PGM")
      , ("pnm", "PNM")
      ]

-- | Width and height from a PNG, GIF, BMP or JPEG header.
imageDimensions :: ByteString -> Maybe (Int, Int)
imageDimensions bs
  | BS.take 8 bs == BS.pack [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a] = (,) <$> be 16 4 <*> be 20 4
  | BS.take 3 bs == BS.pack [0x47, 0x49, 0x46] = (,) <$> le 6 2 <*> le 8 2
  | BS.take 2 bs == BS.pack [0x42, 0x4d] = (,) <$> le 18 4 <*> (abs32 <$> le 22 4)
  | BS.take 2 bs == BS.pack [0xff, 0xd8] = jpeg 2
  | otherwise = Nothing
  where
    bytes at n = let piece = BS.take n (BS.drop at bs) in if BS.length piece == n then Just (map fromIntegral (BS.unpack piece)) else Nothing
    be at n = foldl (\acc b -> acc `shiftL` 8 .|. b) 0 <$> bytes at n
    le at n = foldr (\b acc -> acc `shiftL` 8 .|. b) 0 <$> bytes at n
    -- A BMP stored top-down has a negative height.
    abs32 h = if h >= 0x80000000 then 0x100000000 - h else h
    -- JPEG: walk the segments to a start-of-frame one.
    jpeg at = do
      [marker, kind] <- bytes at 2 :: Maybe [Int]
      if marker /= 0xff
        then Nothing
        else
          if kind `elem` [0xc0 .. 0xcf] && kind `notElem` [0xc4, 0xc8, 0xcc]
            then (\h w -> (w, h)) <$> be (at + 5) 2 <*> be (at + 7) 2
            else be (at + 2) 2 >>= \len -> jpeg (at + 2 + len)

-- | The text an image's document holds: what a front end that cannot draw
-- it shows instead.
describeImage :: ImageInfo -> Text
describeImage i =
  T.unlines
    [ imgFormat i <> " image" <> maybe "" (\(w, h) -> ", " <> T.pack (show w) <> " × " <> T.pack (show h) <> " pixels") (imgDimensions i) <> ", " <> size (imgBytes i)
    , "(him-gui shows the image here)"
    ]
  where
    size n
      | n < 1024 = T.pack (show n) <> " bytes"
      | n < 1024 * 1024 = T.pack (show (n `div` 1024)) <> " KB"
      | otherwise = T.pack (show (n `div` (1024 * 1024))) <> " MB"
