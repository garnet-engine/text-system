{% if flag?(:win32) %}
  @[Link("advapi32")]
  lib LibGarnetFontRegistry
    fun RegEnumValueW(hKey : LibC::HKEY, dwIndex : LibC::DWORD, lpValueName : LibC::LPWSTR, lpcchValueName : LibC::DWORD*,
                      lpReserved : LibC::DWORD*, lpType : LibC::DWORD*, lpData : UInt8*, lpcbData : LibC::DWORD*) : LibC::DWORD
  end
{% end %}

module Garnet::Text
  # Finds the font file of an installed family by name where Core Text is
  # not available: from the Windows font registry
  # (`HKLM`/`HKCU\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts`) on
  # Windows, through fontconfig's `fc-match` elsewhere.
  module InstalledFonts
    # The registry key listing installed fonts on Windows.
    REGISTRY_KEY = "SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Fonts"

    # The file of *family*'s bold face when *bold*, else its regular face,
    # or `nil` when that face is not installed.
    def self.find(family : String, *, bold : Bool = false) : String?
      {% if flag?(:win32) %}
        windows_file(family, bold)
      {% else %}
        fontconfig_file(family, bold)
      {% end %}
    end

    # Whether the Windows font registry value *value_name*, such as
    # `"Arial Bold (TrueType)"` or `"Cambria & Cambria Math (TrueType)"`,
    # names *family*'s bold face (when *bold*) or its regular face.
    def self.registry_entry?(value_name : String, family : String, bold : Bool) : Bool
      wanted = (bold ? "#{family} Bold" : family).strip.downcase
      faces = value_name.sub(/\s*\([^)]*\)\s*\z/, "").split(" & ")
      faces.any? { |face| face.strip.downcase == wanted }
    end

    # The path of a registry font *file* value: an absolute path for
    # per-user fonts, otherwise a file name in *fonts_dir*.
    def self.registry_path(file : String, fonts_dir : String) : String
      path = Path.windows(file)
      path.absolute? ? path.to_s : (Path.windows(fonts_dir) / file).to_s
    end

    {% if flag?(:win32) %}
      private def self.windows_file(family : String, bold : Bool) : String?
        windows = ENV["WINDIR"]? || ENV["SystemRoot"]? || "C:\\Windows"
        fonts_dir = (Path.windows(windows) / "Fonts").to_s
        {LibC::HKEY_CURRENT_USER, LibC::HKEY_LOCAL_MACHINE}.each do |root|
          each_registry_font(root) do |name, file|
            next unless registry_entry?(name, family, bold)
            path = registry_path(file, fonts_dir)
            return path if File.file?(path)
          end
        end
        nil
      end

      private def self.each_registry_font(root : LibC::HKEY, & : String, String ->) : Nil
        return unless LibC.RegOpenKeyExW(root, REGISTRY_KEY.to_utf16, 0, LibC::REGSAM::QUERY_VALUE, out key) == 0
        begin
          name = Slice(UInt16).new(16_384)
          data = Bytes.new(65_536)
          index = 0_u32
          loop do
            name_size = name.size.to_u32
            data_size = data.size.to_u32
            status = LibGarnetFontRegistry.RegEnumValueW(key, index, name, pointerof(name_size), nil, out kind, data, pointerof(data_size))
            break unless status == 0
            index += 1
            next unless kind == 1 || kind == 2 # REG_SZ, REG_EXPAND_SZ
            file = String.from_utf16(data[0, data_size].unsafe_slice_of(UInt16)).rstrip('\0')
            yield String.from_utf16(name[0, name_size]), file
          end
        ensure
          LibC.RegCloseKey(key)
        end
      end
    {% else %}
      private def self.fontconfig_file(family : String, bold : Bool) : String?
        output = IO::Memory.new
        pattern = bold ? "#{family}:style=Bold" : "#{family}:style=Regular"
        status = Process.run("fc-match", ["--format=%{family}\n%{file}", pattern], output: output, error: Process::Redirect::Close)
        return unless status.success?
        families, file = output.to_s.split('\n', 2)
        # fc-match always answers with some font; accept it only for the
        # family asked for.
        return unless families.split(',').any? { |name| name.strip.compare(family, case_insensitive: true) == 0 }
        file.presence.try(&.strip).try { |path| File.file?(path) ? path : nil }
      rescue File::NotFoundError | IO::Error
        nil
      end
    {% end %}
  end
end
