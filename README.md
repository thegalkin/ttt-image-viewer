# image-viewer for ttt

Open photos and other image formats that [ttt](https://github.com/eugenioenko/ttt) cannot decode on its own (WebP, HEIC, AVIF, BMP, TIFF, ICO, PSD, TGA, JP2, JXL) in an editor tab.

PNG, JPEG and GIF are handled by ttt natively. Terminals with the Kitty graphics protocol (Kitty, Ghostty, WezTerm, Konsole) show the picture; other terminals show the file name.

Conversion is done by [`vipsthumbnail`](https://www.libvips.org/) (libvips): fast, low memory, and available on Linux, macOS and Windows.

## Requirements

- [ttt](https://github.com/eugenioenko/ttt) 1.8.0 or newer (plugin file handlers and image widgets)
- `vipsthumbnail` from libvips on `PATH`

| Platform | Install |
|----------|---------|
| macOS | `brew install vips` |
| Debian / Ubuntu | `sudo apt install libvips-tools` |
| Arch | `sudo pacman -S libvips` |
| Fedora | `sudo dnf install libvips-tools` |
| Windows | `winget install libvips.libvips` or `scoop install libvips` |

## Install

In ttt, run **Plugins: Install from URL** and enter `https://github.com/thegalkin/ttt-image-viewer`, then approve the permissions. Or clone it into your config directory:

```sh
git clone https://github.com/thegalkin/ttt-image-viewer ~/.config/ttt/plugins/image-viewer
```

Then restart ttt (or run **Plugins: Reload All**).

## Permissions

| Permission | Why |
|------------|-----|
| `editor.file_handlers` | Open the listed image extensions in an editor tab instead of the binary file card. |
| `system.exec`: `vipsthumbnail` | Decode the image and encode a PNG for the tab. |

The plugin reads no files with `fs.*`, makes no network requests, and stores nothing.

## How it works

- On open, `vipsthumbnail --size 2560x2560> --output .png <path>` runs asynchronously, so the editor stays responsive.
- libvips decodes the image, applies the EXIF orientation, shrinks it to fit within 2560 pixels on the long side (smaller images keep their size), and writes a PNG to stdout.
- The PNG bytes go straight to ttt's image widget, which scales them to the tab.
- Failures (corrupt file, missing `vipsthumbnail`) show the error in the tab.
- A 60-second timeout and a 60 MB output cap stop runaway conversions; the image widget itself refuses pictures over 40 megapixels.

## Limitations

- No zoom, pan or page navigation: one image per tab, scaled to fit.
- Animated WebP/GIF/HEIC sequences show the first frame.
- The converted PNG is held in memory for as long as the tab stays open.
- Images need a terminal with Kitty graphics support; elsewhere only the file name is shown.

## License

MIT
