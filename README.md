# image-viewer for ttt

Open photos and other image formats that [ttt](https://github.com/eugenioenko/ttt) cannot decode on its own (WebP, HEIC, AVIF, BMP, TIFF, ICO, PSD, TGA, JP2, JXL) in an editor tab.

PNG, JPEG and GIF are handled by ttt natively. Terminals with the Kitty graphics protocol (Kitty, Ghostty, WezTerm, Konsole) show the picture; other terminals show the file name.

Conversion is done by [`vipsthumbnail`](https://www.libvips.org/) (libvips): fast, low memory, and available on Linux, macOS and Windows.

## Requirements

The plugin manifest only declares ttt permissions (ttt has no dependency field), so dependencies are listed here, in the plugin description shown in the **Plugins** panel, and in the error shown in a tab when a tool is missing.

- [ttt](https://github.com/eugenioenko/ttt) 1.8.0 or newer (plugin file handlers and image widgets)
- [libvips](https://www.libvips.org/) providing **both** `vipsthumbnail` and `vips` on `PATH`

| Platform | Install |
|----------|---------|
| macOS | `brew install vips` |
| Debian / Ubuntu | `sudo apt install libvips-tools` |
| Arch | `sudo pacman -S libvips` |
| Fedora | `sudo dnf install libvips-tools` |
| Windows | `winget install libvips.libvips` or `scoop install libvips` |

Check the installation with `vipsthumbnail --version && vips --version`.

## Install

In ttt, run **Plugins: Install from URL** and enter `https://github.com/thegalkin/ttt-image-viewer`, then approve the permissions. Or clone it into your config directory:

```sh
git clone https://github.com/thegalkin/ttt-image-viewer ~/.config/ttt/plugins/image-viewer
```

Then restart ttt (or run **Plugins: Reload All**).

## Controls

A toolbar above the picture has buttons for rotate left/right, mirror horizontally/vertically, zoom out/in and reset, plus the standard ttt image glyph (U+E60D, a Nerd Font glyph) with the format extension and the current zoom, rotation and mirror state.

| Key or mouse | Action |
|--------------|--------|
| `r` | Rotate clockwise |
| `R` (Shift+r) | Rotate counter-clockwise |
| `h` | Mirror horizontally |
| `v` | Mirror vertically |
| `+` or `=` | Zoom in |
| `-` | Zoom out |
| `0` | Reset rotation, mirror and zoom |
| Mouse wheel up / down | Zoom in / out |

Zoom starts at **100% = fit to window** (`fit` never enlarges a small image). The range is 25% to 800% in 1.25x steps. Zooming in crops the visible part around the image center.

## Permissions

| Permission | Why |
|------------|-----|
| `editor.file_handlers` | Open the listed image extensions in an editor tab instead of the binary file card. |
| `system.exec`: `vipsthumbnail`, `vips` | Decode the image once, then rotate, mirror, crop and resize the rendered view. |

The plugin reads no files with `fs.*`, makes no network requests, and stores nothing.

## How it works

- On open, `vipsthumbnail --size 4096x4096> --output .png <path>` runs asynchronously. libvips applies the EXIF orientation, shrinks the image to at most 4096 pixels on the long side (smaller images keep their size), and writes a PNG to stdout. That decoded PNG is kept in memory as the base.
- Every rotation, mirror or zoom builds a fresh `vips` pipeline from the base PNG: `rot` and `flip` for orientation, `crop` for the zoomed viewport, then `resize` to the tab's pixel size. Images travel between operations as raw bytes on stdin/stdout, so no temporary files are written and no `fs.*` access is needed.
- Only the viewport-sized PNG is handed to ttt's image widget, so the terminal never receives a full-resolution picture. Rapid input cancels the previous pipeline, so a fast wheel spin never piles up work.
- Failures (corrupt file, missing libvips tools) show the error in the tab.
- A 30-second timeout and a 60 MB output cap stop runaway conversions; the image widget itself refuses pictures over 40 megapixels.

## Limitations

- No panning: zooming in keeps the viewport centered on the image.
- Animated WebP/GIF/HEIC sequences show the first frame.
- The decoded base PNG is held in memory for as long as the tab stays open.
- Images need a terminal with Kitty graphics support; elsewhere only the file name is shown.

## Demo

Screenshots of the plugin inside ttt (ttt UI only, Ghostty terminal):

![image-viewer](demo/view.jpg)

![rotate, mirror and zoom controls](demo/controls.jpg)

## Test images

`test-images/` contains the [Lenna](https://en.wikipedia.org/wiki/Lenna) test image encoded in every format the plugin handles: WebP, HEIC, HEIF, AVIF, BMP, TIFF, ICO, PSD, TGA, JP2 and JXL. See [`test-images/README.md`](test-images/README.md) for the file list and source.

```sh
ttt test-images/lenna.webp
```

## License

MIT (the Lenna test image in `test-images/` is a third-party codec test fixture; see `test-images/README.md`).
