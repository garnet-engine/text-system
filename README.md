# Garnet system fonts

`require "garnet-text-system"` provides the platform's fonts as
[`Garnet::Text::Font`](../text/README.md)s, so games need not ship or locate
font files for interface text.

```crystal
family = Garnet::Text.system_family               # the system UI font
bold = Garnet::Text.system_family(bold: true)
serif = Garnet::Text.system_family("Georgia")     # an installed family, by name
world.add_plugin(MyHud.new(family))
```

On macOS and iOS, `Garnet::Text::SystemFont.new(name = nil, bold: false)`
opens the system UI font, or an installed family by family, full or
PostScript name (`Text::Error` if it is not installed), through Core Text.
`shape` lays out a run with a `CTLine`: kerning, ligatures and the run's
direction (`direction: :rtl` sets the base writing direction) are applied, and
glyphs come back in visual order with UTF-8 cluster ranges like the HarfBuzz
adapter's. Metrics, advances and outlines are em-normalized.

Core Text substitutes other installed fonts for characters the font lacks
(emoji, CJK, Arabic, ...). Those glyphs keep working through the same
`SystemFont`: glyph IDs carry the supplying font's slot in their upper 16
bits, and `glyph_path` outlines them from that font. `supports?(char)` is
true whenever the font or Core Text's fallback covers the character, so a
`SystemFont` is a good last entry in a `FontFamily`.

Elsewhere, `Garnet::Text.system_family` loads the first installed file in
`Garnet::Text::SYSTEM_FONT_PATHS` (DejaVu Sans, Noto Sans or Liberation Sans
on Linux, Segoe UI or Arial on Windows) with the HarfBuzz adapter. On Windows
the files are looked up in the Windows directory's `Fonts` folder
(`%WINDIR%\Fonts`), so they are found wherever Windows is installed;
`Garnet::Text.system_font_paths` lists the candidates in order.

Named families work there too. `system_family("Georgia", bold: true)` finds
the face's file through `Garnet::Text::InstalledFonts`. On Windows that is
the font registry (per-user fonts first, then the machine's); elsewhere it is
fontconfig's `fc-match`, accepted only when it answers with the family
asked for. A family without a bold face falls back to its regular face, and a
family that is not installed raises `Text::Error`.

On Windows the HarfBuzz, FriBidi and libunibreak libraries come from
[vcpkg](https://vcpkg.io):
`vcpkg install "harfbuzz[core]" fribidi libunibreak --triplet x64-windows`,
with `<vcpkg>\installed\x64-windows\lib` on `CRYSTAL_LIBRARY_PATH` and
`<vcpkg>\installed\x64-windows\bin` on `PATH` (`garnet build` copies the
DLLs beside the executable from there). The postinstall `make` has nothing
to build on Windows but needs GNU make on `PATH` (for example
`choco install make`).

## Native piece

`native/system_font.c` is a small C bridge over Core Text. Desktop macOS
builds link `native/libgarnet_text_system.a`, which the shard's postinstall
(`make -C native`, run by `scripts/garnet env --natives` and `garnet build`)
builds; the Makefile builds nothing on other platforms. iOS apps compile the
source beside the shared host: list it in the project's iOS target, with the
CoreText framework:

```json
"ios": {"platform": "ios", "backend": "metal", "entry": "ios.cr",
        "host": "../../native/ios/host.m", "frameworks": ["CoreText", ...],
        "link": ["../../../text-system/native/system_font.c"]}
```

Fonts are retained Core Text objects released by the font's finalizer; they
hold no GPU memory.
