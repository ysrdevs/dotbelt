# Vendor

Two encoders macOS does not have. Their sources are here unchanged, and `build.sh` builds each as a library that Dotbelt loads when it needs it.

| | Version | Writes | Licence | From |
| --- | --- | --- | --- | --- |
| `lame` | 3.100 | MP3 | LGPL (`lame/COPYING`) | https://lame.sourceforge.io |
| `libwebp` | 1.6.0 | WebP | BSD (`libwebp/COPYING`) | https://developers.google.com/speed/webp |

- **LAME:** `lame-3.100.tar.gz`, SHA-256 `ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e`. Only the encoder is here (`libmp3lame`, `include/lame.h`). `lame/config.h` is the one file written for Dotbelt: it stands in for what LAME's configure script would work out.
- **libwebp:** `libwebp-1.6.0.tar.gz`, SHA-256 `e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564`. Here are `src/dec`, `src/dsp`, `src/enc`, `src/utils`, `src/webp` and `sharpyuv`.

LAME is kept as a library of its own, `libmp3lame.dylib`, inside the app, so that anyone can put their own build of it in its place, as its licence asks.

```bash
Vendor/build.sh build/codecs
```

Xcode runs the same script when it builds the app.
