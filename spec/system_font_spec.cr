require "spec"
require "../src/garnet-text-system"

private alias T = Garnet::Text

describe "Garnet::Text.system_family" do
  it "returns a family whose font shapes and outlines text" do
    family = T.system_family
    font = family.fonts.first
    run = font.shape("Garnet", 20_f32)
    run.glyphs.size.should eq(6)
    run.advance_x.should be > 30_f32
    run.bounds.should_not be_nil
    font.metrics.line_height(10).should be > 8_f32
  end
end

describe "Garnet::Text.system_font_paths" do
  it "tries bold faces before the regular ones" do
    bold = T.system_font_paths(bold: true)
    regular = T.system_font_paths
    regular.each { |path| bold.should contain(path) }
    {% if flag?(:win32) %}
      # The Windows directory's own Segoe UI and Arial files come first.
      Path.windows(bold.first).basename.downcase.should eq("segoeuib.ttf")
      Path.windows(regular.first).basename.downcase.should eq("segoeui.ttf")
    {% else %}
      bold.should eq(T::SYSTEM_FONT_PATHS[:bold] + T::SYSTEM_FONT_PATHS[:regular])
      regular.should eq(T::SYSTEM_FONT_PATHS[:regular])
    {% end %}
  end

  {% if flag?(:win32) %}
    it "finds Segoe UI or Arial in the Windows Fonts folder" do
      windows = ENV["WINDIR"]? || ENV["SystemRoot"]? || "C:\\Windows"
      fonts = (Path.windows(windows) / "Fonts").to_s.downcase
      {false, true}.each do |bold|
        found = T.system_font_paths(bold: bold).find { |path| File.file?(path) }
        found.should_not be_nil
        next unless found
        Path.windows(found).parent.to_s.downcase.should eq(fonts)
        Path.windows(found).basename.downcase.should match(bold ? /^(segoeuib|arialbd)\.ttf$/ : /^(segoeui|arial)\.ttf$/)
      end
      bold = T.system_family(bold: true).fonts.first.shape("Garnet", 20_f32)
      regular = T.system_family.fonts.first.shape("Garnet", 20_f32)
      bold.advance_x.should be > regular.advance_x
    end
  {% end %}
end

{% unless flag?(:darwin) %}
  describe T::InstalledFonts do
    it "matches Windows font registry entries by family and face" do
      T::InstalledFonts.registry_entry?("Arial (TrueType)", "Arial", false).should be_true
      T::InstalledFonts.registry_entry?("Arial Bold (TrueType)", "arial", true).should be_true
      T::InstalledFonts.registry_entry?("Arial Bold (TrueType)", "Arial", false).should be_false
      T::InstalledFonts.registry_entry?("Arial Black (TrueType)", "Arial", false).should be_false
      T::InstalledFonts.registry_entry?("Cambria & Cambria Math (TrueType)", "Cambria Math", false).should be_true
      T::InstalledFonts.registry_entry?("Segoe UI Variable (TrueType)", "Segoe UI", false).should be_false
    end

    it "resolves registry file values against the Fonts folder unless absolute" do
      T::InstalledFonts.registry_path("arialbd.ttf", "C:\\Windows\\Fonts").should eq("C:\\Windows\\Fonts\\arialbd.ttf")
      T::InstalledFonts.registry_path("C:\\Users\\me\\Fonts\\x.ttf", "C:\\Windows\\Fonts").should eq("C:\\Users\\me\\Fonts\\x.ttf")
    end

    it "raises for a family that is not installed" do
      expect_raises(T::Error, /not installed/) { T.system_family("No Such Garnet Family") }
    end

    {% if flag?(:win32) %}
      it "opens installed Windows families by name, with their bold faces" do
        {"Arial" => {"arial.ttf", "arialbd.ttf"}, "Georgia" => {"georgia.ttf", "georgiab.ttf"}}.each do |family, (regular, bold)|
          Path.windows(T::InstalledFonts.find(family).to_s).basename.downcase.should eq(regular)
          Path.windows(T::InstalledFonts.find(family, bold: true).to_s).basename.downcase.should eq(bold)
        end
        regular = T.system_family("Arial").fonts.first.shape("Garnet", 20_f32)
        bold = T.system_family("Arial", bold: true).fonts.first.shape("Garnet", 20_f32)
        bold.advance_x.should be > regular.advance_x
      end
    {% end %}
  end
{% end %}

{% if flag?(:darwin) %}
  describe T::SystemFont do
    it "shapes with kerning, maps clusters to UTF-8 bytes and orders glyphs visually" do
      font = T::SystemFont.new
      run = font.shape("AVé", 32_f32)
      glyphs = run.glyphs
      glyphs.map { |glyph| {glyph.byte_start, glyph.byte_end} }.should eq([{0, 1}, {1, 2}, {2, 4}])
      glyphs.each_cons(2) { |(a, b)| b.x.should be > a.x }
      glyphs.sum(&.advance_x).should be_close(run.advance_x, 0.01)
      # "AV" kerns tighter than the two letters' separate advances.
      separate = font.shape("A", 32_f32).advance_x + font.shape("V", 32_f32).advance_x
      font.shape("AV", 32_f32).advance_x.should be <= separate
      font.glyph_path(glyphs[0].id).should be(font.glyph_path(glyphs[0].id))
      expect_raises(ArgumentError) { font.shape("a\nb", 12_f32) }
    end

    it "opens named families in bold and rejects missing ones" do
      bold = T::SystemFont.new("Helvetica", bold: true)
      bold.name.should eq("Helvetica")
      bold.bold?.should be_true
      regular = T::SystemFont.new("Helvetica")
      bold.shape("Hello", 20_f32).advance_x.should be > regular.shape("Hello", 20_f32).advance_x
      expect_raises(T::Error) { T::SystemFont.new("No Such Font Garnet") }
      T::SystemFont.family(bold: true).fonts.first.as(T::SystemFont).bold?.should be_true
    end

    it "falls back to other system fonts for characters the font lacks" do
      font = T::SystemFont.new("Helvetica")
      font.supports?('世').should be_true
      run = font.shape("A世", 24_f32)
      run.glyphs.size.should eq(2)
      ids = run.glyphs.map(&.id)
      (ids[1] >> 16).should be > 0 # supplied by a fallback font
      path = font.glyph_path(ids[1])
      path.should be(font.glyph_path(ids[1]))
      run.bounds.not_nil![2].should be > 20
    end

    it "shapes right-to-left runs" do
      font = T::SystemFont.new
      run = font.shape("سلام", 24_f32, direction: :rtl)
      run.glyphs.should_not be_empty
      run.glyphs.each_cons(2) { |(a, b)| b.x.should be >= a.x }
      run.glyphs.first.byte_start.should be > 0 # the last letter is leftmost
    end
  end
{% end %}
