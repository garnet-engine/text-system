require "garnet-content"
require "garnet-text"
require "garnet-text-layout"
{% unless flag?(:darwin) %}
  require "garnet-text-harfbuzz"
  require "./garnet-text-system/installed_fonts"
{% end %}

{% if flag?(:darwin) %}
  # Core Text bridge (`native/system_font.c`). Desktop builds link the
  # archive the shard's postinstall builds; iOS apps compile the source beside
  # their host and link CoreText.
  {% unless flag?(:ios) %}
    @[Link(ldflags: "#{__DIR__}/../native/libgarnet_text_system.a")]
    @[Link(framework: "CoreText")]
    @[Link(framework: "CoreGraphics")]
    @[Link(framework: "CoreFoundation")]
  {% end %}
  lib LibGarnetTextSystem
    alias Outline = (Void*, Int32, Float32, Float32, Float32, Float32, Float32, Float32 -> Void)
    alias GlyphSink = (Void*, Void*, UInt16, LibC::Long, Float32, Float32, Float32, Float32 -> Void)

    fun create = garnet_text_system_font_create(name : UInt8*, bold : Int32) : Void*
    fun retain = garnet_text_system_font_retain(font : Void*)
    fun release = garnet_text_system_font_release(font : Void*)
    fun metrics = garnet_text_system_font_metrics(font : Void*, ascent : Float32*, descent : Float32*, leading : Float32*)
    fun supports = garnet_text_system_font_supports(font : Void*, text : UInt16*, length : LibC::Long) : Int32
    fun shape = garnet_text_system_font_shape(font : Void*, text : UInt16*, length : LibC::Long, rtl : Int32,
                                              context : Void*, sink : GlyphSink)
    fun outline = garnet_text_system_font_outline(font : Void*, glyph : UInt16, context : Void*, callback : Outline)
  end
{% end %}

module Garnet::Text
  {% if flag?(:darwin) %}
    # A platform font through Core Text (macOS and iOS): the system UI font,
    # or an installed family by name, shaped with kerning and ligatures.
    #
    # Core Text falls back to other installed fonts for characters the font
    # lacks (emoji, CJK, Arabic, ...), so `#supports?` is true for anything
    # some system font covers; glyphs from fallback fonts render through this
    # font object. Combine it with other fonts in a `FontFamily` as usual.
    #
    # ```
    # ui = Garnet::Text::SystemFont.family # the system UI font
    # bold = Garnet::Text::SystemFont.family(bold: true)
    # serif = Garnet::Text::SystemFont.new("Georgia") # raises Text::Error if not installed
    # ```
    class SystemFont < Font
      # The family name, or `nil` for the system UI font.
      getter name : String?
      getter? bold : Bool
      # Core Text fonts by glyph slot; slot 0 is this font and later slots
      # are fallback fonts Core Text substituted while shaping.
      @fonts : Array(Void*)
      @slots = {} of UInt64 => Int32
      @paths = {} of UInt32 => Vector::Path
      @lock = Thread::Mutex.new
      @metrics : Metrics

      # Opens *name* (a family, full or PostScript name), or the system UI
      # font when `nil`, in its regular or *bold* style.
      def initialize(@name : String? = nil, *, @bold : Bool = false)
        handle = LibGarnetTextSystem.create(@name.try(&.to_unsafe) || Pointer(UInt8).null, @bold ? 1 : 0)
        raise Error.new("System font #{@name.inspect} is not installed") if handle.null?
        @fonts = [handle]
        @slots[handle.address] = 0
        LibGarnetTextSystem.metrics(handle, out ascent, out descent, out leading)
        @metrics = Metrics.new(ascent, descent, leading)
      end

      # A family of just this font.
      def self.family(name : String? = nil, *, bold : Bool = false) : FontFamily
        FontFamily.new([new(name, bold: bold).as(Font)])
      end

      def finalize
        @fonts.each { |font| LibGarnetTextSystem.release(font) }
      end

      def metrics : Metrics
        @metrics
      end

      def supports?(char : Char) : Bool
        units = SystemFont.utf16(char)
        LibGarnetTextSystem.supports(@fonts[0], units.to_unsafe, units.size) != 0
      end

      # Glyph IDs carry the supplying font's slot in their upper 16 bits.
      def glyph_path(id : UInt32) : Vector::Path
        @lock.synchronize do
          @paths[id] ||= begin
            font = @fonts[id >> 16]? || raise ArgumentError.new("Unknown glyph #{id}")
            Vector::Path.build do |path|
              LibGarnetTextSystem.outline(font, (id & 0xffff).to_u16, Box.box(path), ->(context : Void*, kind : Int32, a : Float32, b : Float32, c : Float32, d : Float32, e : Float32, f : Float32) do
                pen = Box(typeof(path)).unbox(context)
                case kind
                when 0 then pen.move_to(a, b)
                when 1 then pen.line_to(a, b)
                when 2 then pen.quadratic_to(a, b, c, d)
                when 3 then pen.curve_to(a, b, c, d, e, f)
                when 4 then pen.close
                end
              end)
            end
          end
        end
      end

      # Shapes one run with Core Text. *script*, *language* and *features*
      # are accepted for interface compatibility; Core Text chooses them from
      # the text. Vertical directions shape horizontally.
      def shape(text : String, size : Float32, direction : Direction = Direction::LTR, script : String? = nil,
                language : String = "und", features : Enumerable(String) = [] of String) : GlyphRun
        raise ArgumentError.new("Font size must be finite within (0,4096]") unless size.finite? && 0 < size <= 4096
        raise ArgumentError.new("Invalid text encoding") unless text.valid_encoding?
        if text.each_char.any? { |char| char.ord < 32 || 0x7f <= char.ord < 0xa0 || char == '\u2028' || char == '\u2029' }
          raise ArgumentError.new("Shape a single run without line breaks or control characters")
        end
        units = [] of UInt16
        offsets = [] of Int32
        byte = 0
        text.each_char do |char|
          SystemFont.utf16(char).each do |unit|
            units << unit
            offsets << byte
          end
          byte += char.bytesize
        end
        raw = [] of Tuple(UInt32, Int32, Float32, Float32, Float32, Float32)
        state = {self, raw}
        LibGarnetTextSystem.shape(@fonts[0], units.to_unsafe, units.size, direction.rtl? ? 1 : 0, Box.box(state),
          ->(context : Void*, font : Void*, glyph : UInt16, index : LibC::Long, x : Float32, y : Float32, advance_x : Float32, advance_y : Float32) do
            owner, glyphs = Box(Tuple(SystemFont, Array(Tuple(UInt32, Int32, Float32, Float32, Float32, Float32)))).unbox(context)
            slot = owner.slot(font)
            glyphs << {(slot.to_u32 << 16) | glyph, index.to_i32, x, y, advance_x, advance_y}
          end)
        boundaries = raw.map { |entry| offsets[entry[1]]? || 0 }.uniq.sort!
        boundaries << text.bytesize
        ends = {} of Int32 => Int32
        boundaries.each_cons(2) { |pair| ends[pair[0]] = pair[1] }
        # Positions are in visual order along the line.
        glyphs = raw.sort_by { |entry| entry[2] }.map do |(id, index, x, y, advance_x, advance_y)|
          first = offsets[index]? || 0
          Glyph.new(id, first, ends[first]? || text.bytesize, x * size, -y * size, advance_x * size, -advance_y * size)
        end
        GlyphRun.new(self, text, size, glyphs, direction)
      end

      # :nodoc:
      # The glyph slot of a Core Text font, retaining fonts seen for the first time.
      protected def slot(font : Void*) : Int32
        @lock.synchronize do
          @slots[font.address]? || begin
            raise Error.new("Too many fallback fonts in one SystemFont") if @fonts.size >= 0xffff
            LibGarnetTextSystem.retain(font)
            @fonts << font
            @slots[font.address] = @fonts.size - 1
          end
        end
      end

      # :nodoc:
      def self.utf16(char : Char) : Array(UInt16)
        ord = char.ord
        if ord <= 0xffff
          [ord.to_u16]
        else
          value = ord - 0x10000
          [(0xd800 + (value >> 10)).to_u16, (0xdc00 + (value & 0x3ff)).to_u16]
        end
      end
    end
  {% end %}

  # Font files tried, in order, by `.system_family` where Core Text is not
  # available. The Windows entries assume the usual `C:\Windows`; on Windows,
  # `.system_font_paths` tries the same files under the actual `%WINDIR%\Fonts`
  # first.
  SYSTEM_FONT_PATHS = {
    regular: [
      "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
      "/usr/share/fonts/TTF/DejaVuSans.ttf",
      "/usr/share/fonts/dejavu/DejaVuSans.ttf",
      "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
      "/usr/share/fonts/noto/NotoSans-Regular.ttf",
      "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
      "C:\\Windows\\Fonts\\segoeui.ttf",
      "C:\\Windows\\Fonts\\arial.ttf",
    ],
    bold: [
      "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
      "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
      "/usr/share/fonts/dejavu/DejaVuSans-Bold.ttf",
      "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf",
      "/usr/share/fonts/noto/NotoSans-Bold.ttf",
      "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
      "C:\\Windows\\Fonts\\segoeuib.ttf",
      "C:\\Windows\\Fonts\\arialbd.ttf",
    ],
  }

  # The platform's default interface font as a `FontFamily`: the system UI
  # font through Core Text on macOS and iOS (`SystemFont`), otherwise the
  # first installed file in `SYSTEM_FONT_PATHS` through HarfBuzz. Pass
  # *name* to pick an installed family instead: through Core Text on Apple
  # platforms, the Windows font registry on Windows and fontconfig elsewhere
  # (see `InstalledFonts`). A family without a bold face falls back to its
  # regular face; one that is not installed raises `Text::Error`.
  #
  # ```
  # family = Garnet::Text.system_family
  # world.add_plugin(MyHud.new(family, Garnet::Text.system_family(bold: true)))
  # ```
  def self.system_family(name : String? = nil, *, bold : Bool = false) : FontFamily
    {% if flag?(:darwin) %}
      SystemFont.family(name, bold: bold)
    {% else %}
      if name
        path = InstalledFonts.find(name, bold: bold) || (bold ? InstalledFonts.find(name) : nil) ||
               raise Error.new("Font family #{name.inspect} is not installed")
      else
        paths = system_font_paths(bold: bold)
        path = paths.find { |candidate| File.file?(candidate) } || raise Error.new("No system font found; tried #{paths.join(", ")}")
      end
      FontFamily.new([HarfBuzzFont.load(Content::FileSource.new(path)).as(Font)])
    {% end %}
  end

  # The font files `.system_family` tries, in order, where Core Text is not
  # available: the bold faces first when *bold*, then the regular ones. On
  # Windows the Segoe UI and Arial files in the Windows directory's `Fonts`
  # folder (`%WINDIR%`, or `%SystemRoot%`) come first, so a Windows
  # installation on another drive still finds them.
  def self.system_font_paths(*, bold : Bool = false) : Array(String)
    paths = bold ? SYSTEM_FONT_PATHS[:bold] + SYSTEM_FONT_PATHS[:regular] : SYSTEM_FONT_PATHS[:regular].dup
    {% if flag?(:win32) %}
      if windows = ENV["WINDIR"]? || ENV["SystemRoot"]?
        fonts = Path.windows(windows) / "Fonts"
        regular = ["segoeui.ttf", "arial.ttf"]
        names = bold ? ["segoeuib.ttf", "arialbd.ttf"] + regular : regular
        paths = names.map { |name| (fonts / name).to_s } + paths
      end
    {% end %}
    paths.uniq
  end
end
