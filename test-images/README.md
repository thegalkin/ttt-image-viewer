# Test images

All files are the same picture — **Lenna** (512×512 test image of a woman in a feathered hat, from [Wikipedia](https://en.wikipedia.org/wiki/Lenna)) — encoded in every image format the plugin handles:

| File | Format | Notes |
|------|--------|-------|
| `lenna.webp` | WebP | lossy, quality 88 |
| `lenna.heic` | HEIC | libheif, quality 85 |
| `lenna.heif` | HEIF | same container as HEIC, `.heif` extension |
| `lenna.avif` | AVIF | quality 80 |
| `lenna.bmp` | BMP | uncompressed |
| `lenna.tif` | TIFF | Zip compression |
| `lenna.tiff` | TIFF | same bytes as `.tif`, `.tiff` extension |
| `lenna.ico` | ICO | 256×256 icon |
| `lenna.psd` | PSD | Photoshop document |
| `lenna.tga` | TGA | Truevision Targa |
| `lenna.jp2` | JPEG 2000 | OpenJPEG via libvips |
| `lenna.jxl` | JPEG XL | libjxl via libvips |
| `hdr-16bit.tiff` | TIFF | 16-bit gradient (96×64) that should trigger the **HDR** badge in the toolbar |

PNG, JPEG and GIF are decoded by ttt itself, so they are not included. All files decode with `vipsthumbnail`/`vips` from libvips.

## Try it in ttt

Open the folder in ttt and pick any image, or open one directly:

```sh
ttt test-images/lenna.webp
```

Expected: the toolbar with rotate/mirror/zoom and metadata/clipboard buttons, Lenna, dimensions `512×512`, zoom `100%`. Try `r`, `R`, `h`, `v`, `+`, `-`, `0`, `m`, `c`, `p` and the mouse wheel; open other files to check every extension. `hdr-16bit.tiff` should show the `HDR` badge. Terminals without the Kitty graphics protocol show a theme-colored Braille text preview instead of the full-color picture.

## Source and license

Image source: [File:Lenna (test image).png](https://en.wikipedia.org/wiki/File:Lenna_%28test_image%29.png) on English Wikipedia (the classic Lenna test image). The Lenna image is a widely used codec test fixture; its rights belong to its original copyright holder, so check before redistributing this folder.
