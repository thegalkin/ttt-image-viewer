# image-viewer for ttt

Open photos and image formats that [ttt](https://github.com/eugenioenko/ttt) cannot decode on its own (WebP, HEIC, AVIF, BMP, TIFF, ICO, PSD, TGA, JP2, JXL), inspect and edit their metadata, and copy or paste images through the system clipboard.

PNG, JPEG and GIF are handled by ttt natively. Terminals using the Kitty graphics protocol (Ghostty, Kitty, WezTerm, Konsole) show the full-color picture; other terminals show a theme-colored Braille text preview of the image, while the toolbar, metadata and copy/paste still work.

Works on macOS, Linux (Wayland and X11) and Windows.

## Requirements

The plugin manifest only declares ttt permissions (ttt has no dependency field), so dependencies are listed here, in the plugin description shown in the **Plugins** panel, and in the error shown in a tab when a tool is missing.

- [ttt](https://github.com/eugenioenko/ttt) 1.8.0 or newer (plugin file handlers and image widgets)
- [libvips](https://www.libvips.org/) providing `vipsthumbnail`, `vips` and `vipsheader` on `PATH`
- [ExifTool](https://exiftool.org/) (`exiftool`) for metadata display, editing and clearing
- [ImageMagick](https://imagemagick.org/) (`magick`) for clipboard image conversion when needed and the monochrome text preview fallback
- System clipboard commands (see [Clipboard](#clipboard)):
  - macOS: built-in `osascript`
  - Linux Wayland: `wl-copy` / `wl-paste` (`wl-clipboard`)
  - Linux X11: `xclip`
  - Windows: built-in PowerShell

### Preview terminal

Only terminals with the Kitty graphics protocol display the full-color image: Ghostty, Kitty, WezTerm and Konsole, as listed in the ttt docs. Terminal.app, iTerm2, tmux and screen do **not** support it — tmux strips graphics.

In those terminals the plugin falls back to a **colored Braille text preview**: ImageMagick resizes the image to the panel's Braille dot grid and emits RGB PPM; brightness is Floyd–Steinberg dithered into Unicode Braille (`U+2800`–`U+28FF`) and each cell gets a named ttt theme style chosen from its average hue (`danger` red, `warning` yellow, `success` green, `syntax_keyword` blue, `syntax_type` cyan, `syntax_string` orange, `syntax_control` violet, `default`/`muted` neutrals). It uses only named theme styles, not arbitrary RGB, so exact colors follow the active ttt theme (a monochrome theme stays monochrome). Rotation, mirror, metadata and copy/paste still work; zoom is not shown in the fallback.

This fallback covers the formats the plugin handles (WebP, HEIC/HEIF, AVIF, BMP, TIFF, ICO, PSD, TGA, JP2, JXL). PNG, JPEG and GIF are opened by ttt's own image viewer, not by the plugin, so in Terminal.app ttt shows its own "Graphics preview is not supported" card for them; open a plugin-handled file such as `test-images/lenna.webp` to see the Braille preview.

If needed, set ttt's `image.protocol` to `auto` (default), `kitty` or `none`. With `none`, ttt never draws images and the text fallback is always used.

### Install the tools

| Platform | libvips | ExifTool | ImageMagick | Clipboard |
|----------|---------|----------|-------------|-----------|
| macOS | `brew install vips` | `brew install exiftool` | `brew install imagemagick` | built-in `osascript` |
| Debian / Ubuntu | `sudo apt install libvips-tools` | `sudo apt install libimage-exiftool-perl` | `sudo apt install imagemagick` | `sudo apt install wl-clipboard` (Wayland) or `sudo apt install xclip` (X11) |
| Arch | `sudo pacman -S libvips` | `sudo pacman -S perl-image-exiftool` | `sudo pacman -S imagemagick` | `sudo pacman -S wl-clipboard` (Wayland) or `sudo pacman -S xclip` (X11) |
| Fedora | `sudo dnf install libvips-tools` | `sudo dnf install perl-Image-ExifTool` | `sudo dnf install ImageMagick` | `sudo dnf install wl-clipboard` (Wayland) or `sudo dnf install xclip` (X11) |
| Windows | `winget install libvips.libvips` or `scoop install libvips` | `winget install OliverBetz.ExifTool` or `scoop install exiftool` | `winget install ImageMagick.ImageMagick` or `scoop install imagemagick` | built-in PowerShell |

Check the installation with `vipsthumbnail --version && vips --version && vipsheader --version && exiftool -ver`. Check `magick -version` and your clipboard command if you use copy/paste.

On Arch, `perl-image-exiftool` installs the binary as `/usr/bin/vendor_perl/exiftool`, which is not always on `PATH`. Symlink it, for example: `ln -s /usr/bin/vendor_perl/exiftool ~/.local/bin/exiftool`.

## Install

In ttt, run **Plugins: Install from URL** and enter `https://github.com/thegalkin/ttt-image-viewer`, then approve the permissions. Or clone it into your config directory:

```sh
git clone https://github.com/thegalkin/ttt-image-viewer ~/.config/ttt/plugins/image-viewer
```

Then restart ttt (or run **Plugins: Reload All**).

## Controls

A toolbar above the picture shows an image-format glyph and the format extension, the original dimensions `W×H`, and an **HDR** badge when the image is HDR (more than 8 bits per channel, float samples, or wide-gamut interpretation such as `rgb16`, `grey16` or `scrgb`). It also has buttons for rotate left/right, mirror horizontally/vertically, zoom out/in, reset, **Meta** (metadata dialog), **Copy** and **Paste**.

| Key or mouse | Action |
|--------------|--------|
| `r` | Rotate clockwise |
| `R` (Shift+r) | Rotate counter-clockwise |
| `h` | Mirror horizontally |
| `v` | Mirror vertically |
| `+` or `=` | Zoom in |
| `-` | Zoom out |
| `0` | Reset rotation, mirror and zoom |
| `m` | Open the metadata dialog |
| `c` | Copy the current image to the system clipboard |
| `p` | Paste an image from the clipboard into the open file |
| Mouse wheel up / down | Zoom in / out |

Zoom starts at **100% = fit to window** (`fit` never enlarges a small image). The range is 25% to 800% in 1.25x steps. Zooming in crops the visible part around the image center.

## Metadata

The **Meta** button (key `m`) opens a dialog with all tags reported by `exiftool`.

- **Clear metadata** removes all tags with `exiftool -all=` after a confirmation. The file is rewritten in place.
- **Edit fields** changes Title, Description, Artist, Copyright, Software, Comment and DateTimeOriginal, and optionally adds a custom tag/value pair. Edits are written in place.
- Some formats — notably JP2 — may be read-only for ExifTool writes. In that case the dialog shows the error.

## Clipboard

- **Copy** (key `c`) puts the current image on the system clipboard as PNG, with the current rotation and mirror applied (decoded base up to 4096 px on the long side).
- **Paste** (key `p`) asks for confirmation, reads an image of any format from the clipboard, converts it to the open file's extension (the current file type), replaces the current file, and reloads it. Pasting overwrites the current file.

## Permissions

| Permission | Why |
|------------|-----|
| `editor.file_handlers` | Open the listed image extensions in an editor tab instead of the binary file card. |
| `system.exec` | Run `vipsthumbnail`, `vips` and `vipsheader` for rendering and size info; `exiftool` for metadata; `magick` for clipboard conversion; OS clipboard commands (`osascript`, `wl-copy`/`wl-paste`, `xclip`, PowerShell) for copy/paste. |
| `system.env` | Read `WAYLAND_DISPLAY` / `XDG_SESSION_TYPE` / `DISPLAY` on Linux to pick Wayland or X11 clipboard commands. |

The plugin reads no files with `fs.*`, makes no network requests, and stores nothing.

## How it works

- On open, `vipsthumbnail --size 4096x4096> --output .png <path>` runs asynchronously. libvips applies EXIF orientation, shrinks the image to at most 4096 pixels on the long side (smaller images keep their size), and writes a PNG to stdout. That decoded PNG is kept in memory as the base.
- `vipsheader` reads the source image's original dimensions and attributes for the toolbar badge; ExifTool (`exiftool`) lists, edits and clears tags in the metadata dialog.
- Every rotation, mirror or zoom builds a fresh `vips` pipeline from the base PNG: `rot` and `flip` for orientation, `crop` for the zoomed viewport, then `resize` to the tab's pixel size. Images travel between operations as raw bytes on stdin/stdout, so no temporary files are written and no `fs.*` access is needed.
- Copy renders a PNG from the base (rotation/mirror applied) and hands it to the OS clipboard command. Paste reads the clipboard image through the OS command, converts it with `vips` (or `magick`) to the current file's extension, and writes it over the current file before reloading.
- Only the viewport-sized PNG is handed to ttt's image widget, so the terminal never receives a full-resolution picture. Rapid input cancels the previous pipeline, so a fast wheel spin never piles up work.
- Without Kitty graphics, the base PNG is filtered, rotated/mirrored and resized by `magick` to the panel's Braille dot grid (RGB PPM), dithered, hue-mapped to named theme styles, and drawn cell by cell with `panel:cell`; it regenerates on resize or rotation.
- Failures (corrupt file, missing tools, read-only metadata) show the error in the tab.
- A 30-second timeout and a 60 MB output cap stop runaway conversions; the image widget itself refuses pictures over 40 megapixels.

## Limitations

- No panning: zooming in keeps the viewport centered on the image.
- HDR detection is a heuristic based on bit depth, sample format and colorspace prefixes; it does not fully characterize HDR or gamut.
- Metadata write support depends on the format and the installed ExifTool; some formats such as JP2 may be read-only.
- Copy/paste requires the system clipboard commands listed above; Linux Wayland needs `wl-clipboard` and X11 needs `xclip`.
- Animated WebP/GIF/HEIC sequences show the first frame.
- The decoded base PNG is held in memory for as long as the tab stays open.
- Terminals without Kitty graphics get a colored Braille preview (theme-palette colors, no zoom); for the full picture use Ghostty, Kitty, WezTerm or Konsole.

## Development

Source modules live in `src/`. `bash scripts/build.sh` regenerates `init.lua` from them — edit `src/` and rebuild rather than editing `init.lua` directly.

## Demo

Screenshots of the plugin inside ttt (ttt UI only, Ghostty terminal):

![image-viewer](demo/view.jpg)

![rotate, mirror and zoom controls](demo/controls.jpg)

Theme-colored Braille fallback when Kitty graphics are unavailable (`image.protocol = none`, Terminal.app/tmux/etc.):

![text fallback](demo/fallback.jpg)

## Test images

`test-images/` contains the [Lenna](https://en.wikipedia.org/wiki/Lenna) test image encoded in every format the plugin handles: WebP, HEIC, HEIF, AVIF, BMP, TIFF, ICO, PSD, TGA, JP2 and JXL. See [`test-images/README.md`](test-images/README.md) for the file list and source.

```sh
ttt test-images/lenna.webp
```

## License

MIT (the Lenna test image in `test-images/` is a third-party codec test fixture; see `test-images/README.md`).
