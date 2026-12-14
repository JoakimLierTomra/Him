# ADR images: image files open as read-only documents, and him-gui draws them

## Context

Opening an image in him showed its bytes as text. A window can draw pictures, so
`him-gui` could show them, as a proof of concept of front ends doing more than the
terminal. The core must stay free of image decoding ([ADR ui-layering](ui-layering.md))
and of new Haskell packages ([ADR boot-libraries-only](boot-libraries-only.md)).

## Decision

- **An image document.** A file whose extension names a format `him-gui` decodes (png,
  jpg/jpeg, gif, bmp, tga, psd, ppm/pgm/pnm; `Him.Image.imageFormat`) opens as a
  read-only document of kind `ImageDoc`. Its text describes the image ("PNG image, 640 ×
  480 pixels, 12 KB"): the size comes from the header (PNG, GIF, BMP, JPEG), read
  without decoding. That text is what the terminal shows; `:w` refuses ("an image
  cannot be written"). The window has no gutter.
- **The frame says where.** `Frame` has `frameImages`: for each window showing an
  image, its text area, the file, and the cells that something drawn later (a popup,
  a picker) covers. The renderer finds those by comparing the frame before and after
  the overlays. The terminal ignores them.
- **him-gui draws.** The front end marks the image's uncovered cells with a flag
  (`flagImage`); the C side decodes the file once with the vendored
  [stb_image](https://github.com/nothings/stb) (`cbits/stb/stb_image.h`, public
  domain / MIT), keeps up to 16 textures, and paints the image there instead of the
  text: centred, scaled down to fit (never up, so small images stay sharp), clipped to
  the flagged cells so popups stay on top.

## Consequences

- Splits, buffers, pickers over an image and zooming the font all work, since the
  image is placed per frame.
- Limitations: a GIF shows its first frame; no zoom or pan inside the image; a file
  changed on disk keeps its cached picture until him-gui restarts; the format comes
  from the extension.
- Another front end (a view model, [ADR ui-layering](ui-layering.md)) can draw images
  from `frameImages` the same way.
