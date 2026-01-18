require 'rbconfig'
require 'sdl3'

module SDL
  class Error < StandardError; end unless defined?(Error)

  def self.raise_error(action)
    err_ptr = SDL.GetError
    detail = err_ptr.nil? || err_ptr.null? ? 'unknown SDL error' : err_ptr.read_string
    raise SDL::Error, "#{action} failed: #{detail}"
  end

  module Compat
    extend self

    def ensure_loaded
      load_libraries unless @libraries_loaded
    end

    def project_root
      @project_root ||= File.expand_path(File.dirname(__FILE__))
    end

    def os
      @os ||= begin
        host = RbConfig::CONFIG['host_os']
        if host =~ /mswin|mingw/
          :windows
        elsif host =~ /darwin/
          :mac
        else
          :linux
        end
      end
    end

    def windows?
      os == :windows
    end

    def library_names
      case os
      when :windows
        { core: 'SDL3.dll', mixer: 'SDL3_mixer.dll', ttf: 'SDL3_ttf.dll' }
      when :mac
        { core: 'libSDL3.dylib', mixer: 'libSDL3_mixer.dylib', ttf: 'libSDL3_ttf.dylib' }
      else
        { core: 'libSDL3.so', mixer: 'libSDL3_mixer.so', ttf: 'libSDL3_ttf.so' }
      end
    end

    def build_candidate(label, dir)
      names = library_names
      if dir && Dir.exist?(dir)
        paths = names.transform_values { |name| File.join(dir, name) }
      else
        dir = nil
        paths = names.dup
      end
      { label: label, dir: dir, names: names, paths: paths }
    end

    def library_candidates
      @library_candidates ||= begin
        candidates = []
        env_dir = ENV['SDL3_DLL_DIR']
        if env_dir && !env_dir.empty?
          candidates << build_candidate('SDL3_DLL_DIR', File.expand_path(env_dir))
        end
        bundled_dir = File.absolute_path( File.join(project_root, 'third_party', 'SDL3') )
        candidates << build_candidate('sdthird_party/SDL3', bundled_dir)
        # candidates << build_candidate('system paths', nil)
        candidates
      end
    end

    def load_libraries
      errors = []
      library_candidates.each do |candidate|
        begin
          attempt_load(candidate)
          @libraries_loaded = true
          return
        rescue => e
          errors << "#{candidate[:label]} (#{e.message})"
        end
      end
      raise SDL::Error, "Failed to load SDL3 runtime. Checked: #{errors.join(', ')}. " \
                        "Place SDL3, SDL3_mixer and SDL3_ttf libraries in third_party/SDL3 or set SDL3_DLL_DIR."
    end

    def attempt_load(candidate)
      libs = candidate[:paths]
      if candidate[:dir]
        [:core, :mixer, :ttf].each do |key|
          path = libs[key]
          raise SDL::Error, "Missing #{path}" unless File.exist?(path)
        end
      end
      dir = candidate[:dir]
      if windows? && dir && defined?(RubyInstaller)
        RubyInstaller::Runtime.add_dll_directory(dir)
      end
      SDL.load_lib(libs[:core], output_error: true,
                   mixer_libpath: libs[:mixer],
                   ttf_libpath: libs[:ttf])
    end

    attr_accessor :current_window, :current_screen

    def managed_surfaces
      @managed_surfaces ||= []
    end

    def register_surface(surface)
      managed_surfaces << surface unless managed_surfaces.include?(surface)
    end

    def unregister_surface(surface)
      managed_surfaces.delete(surface)
    end

    def managed_chunks
      @managed_chunks ||= []
    end

    def register_chunk(ptr)
      managed_chunks << ptr unless ptr.nil? || ptr.null? || managed_chunks.include?(ptr)
    end

    def managed_music
      @managed_music ||= []
    end

    def register_music(ptr)
      managed_music << ptr unless ptr.nil? || ptr.null? || managed_music.include?(ptr)
    end

    def registered_fonts
      @registered_fonts ||= []
    end

    def register_font(font)
      registered_fonts << font unless registered_fonts.include?(font)
    end

    def unregister_font(font)
      registered_fonts.delete(font)
    end

    def to_c_string(text)
      FFI::MemoryPointer.from_string(text.encode(Encoding::UTF_8))
    end

    def make_rect(x, y, w, h)
      rect = SDL::Rect.new
      rect[:x] = x.to_i
      rect[:y] = y.to_i
      rect[:w] = w.to_i
      rect[:h] = h.to_i
      rect
    end

    def extract_color(color)
      case color
      when Array
        r, g, b, a = color
        [r.to_i, g.to_i, b.to_i, (a || 255).to_i]
      when Integer
        if color <= 0xFFFFFFFF
          r = (color >> 16) & 0xFF
          g = (color >> 8) & 0xFF
          b = color & 0xFF
          a = color > 0xFFFFFF ? ((color >> 24) & 0xFF) : 255
          [r, g, b, a]
        else
          [0, 0, 0, 255]
        end
      else
        [0, 0, 0, 255]
      end
    end

    at_exit do
      managed_surfaces.each { |surface| surface.__send__(:destroy_surface!) }
      managed_music.each { |ptr| SDL.MIX_DestroyAudio(ptr) unless ptr.nil? || ptr.null? }
      managed_chunks.each { |ptr| SDL.MIX_DestroyAudio(ptr) unless ptr.nil? || ptr.null? }
      registered_fonts.each { |font| font.close rescue nil }
      SDL::Mixer.shutdown rescue nil
      SDL.MIX_Quit rescue nil
      SDL.TTF_Quit rescue nil
      SDL.DestroyWindow(current_window) if current_window && !current_window.null?
      SDL.Quit rescue nil
    end
  end
end

SDL::Compat.ensure_loaded

module SDL
  SWSURFACE = 0x00000000
  HWSURFACE = 0x00000000
  DOUBLEBUF = 0x00000000
  FULLSCREEN = 0x00000001

  SRCCOLORKEY = 0x00000001
end

module SDL
  module SurfaceBehavior
    def surface_struct
      raise NotImplementedError
    end

    def surface_pointer
      surface_struct.pointer
    end

    def w
      surface_struct[:w]
    end

    def h
      surface_struct[:h]
    end

    def pixel_format
      surface_struct[:format]
    end

    def put(source, x, y)
      dst_rect = SDL::Compat.make_rect(x, y, source.w, source.h)
      SDL.BlitSurface(source.surface_pointer, nil, surface_pointer, dst_rect.pointer)
    end

    def fillRect(x, y, width, height, color)
      if width.nil? && height.nil?
        SDL.FillSurfaceRect(surface_pointer, nil, color_to_pixel(color))
      else
        rect = SDL::Compat.make_rect(x, y, width || w, height || h)
        SDL.FillSurfaceRect(surface_pointer, rect.pointer, color_to_pixel(color))
      end
    end

    def setColorKey(flag, color)
      enable = flag && flag != 0
      SDL.SetSurfaceColorKey(surface_pointer, enable, enable ? color_to_pixel(color) : 0)
    end

    def color_to_pixel(color)
      r, g, b, a = SDL::Compat.extract_color(color)
      SDL.MapSurfaceRGBA(surface_pointer, r, g, b, a)
    end

    def flip
      # default: no-op
    end
  end
end

module SDL
  class Surface < FFI::Struct
    include SurfaceBehavior

    class << self
      alias_method :ffi_new, :new
    end

    def self.wrap(pointer, managed: false)
      surf = ffi_new(pointer)
      surf.instance_variable_set(:@managed_surface, managed)
      surf.instance_variable_set(:@surface_destroyed, false)
      SDL::Compat.register_surface(surf) if managed
      surf
    end

    def self.new(*args)
      if args.length == 1 && args.first.is_a?(FFI::Pointer)
        wrap(args.first, managed: false)
      else
        flags, width, height, template = args
        format = template.is_a?(SDL::Surface) ? template[:format] : SDL::PIXELFORMAT_RGBA8888
        ptr = SDL.CreateSurface(width, height, format)
        SDL.raise_error('SDL_CreateSurface') if ptr.null?
        wrap(ptr, managed: true)
      end
    end

    def loadBMP(path)
      self.class.loadBMP(path)
    end

    def self.loadBMP(path)
      path_ptr = SDL::Compat.to_c_string(path)
      ptr = SDL.LoadBMP(path_ptr)
      SDL.raise_error('SDL_LoadBMP') if ptr.null?
      wrap(ptr, managed: true)
    end

    class << self
      alias_method :load_bmp, :loadBMP
    end

    def destroy
      return unless managed_surface?
      destroy_surface!
      SDL::Compat.unregister_surface(self)
    end

    def managed_surface?
      !!@managed_surface
    end

    def destroy_surface!
      return if @surface_destroyed || pointer.null?
      SDL.DestroySurface(pointer)
      @surface_destroyed = true
    end

    def surface_struct
      self
    end
  end
end

module SDL
  class ScreenSurface
    include SurfaceBehavior

    def initialize(window, fullscreen: false)
      @window = window
      @fullscreen = fullscreen
      refresh_surface_struct
    end

    def surface_struct
      @surface_struct
    end

    def refresh_surface_struct
      ptr = SDL.GetWindowSurface(@window)
      SDL.raise_error('SDL_GetWindowSurface') if ptr.nil? || ptr.null?
      @surface_struct = SDL::Surface.wrap(ptr, managed: false)
    end

    def flip
      SDL.raise_error('SDL_UpdateWindowSurface') unless SDL.UpdateWindowSurface(@window)
    end

    def toggleFullScreen
      @fullscreen = !@fullscreen
      SDL.raise_error('SDL_SetWindowFullscreen') unless SDL.SetWindowFullscreen(@window, @fullscreen)
      refresh_surface_struct
      self
    end
  end
end

module SDL
  def self.init(flags)
    SDL::Compat.ensure_loaded
    SDL.raise_error('SDL_Init') unless SDL.Init(flags)
  end

  def self.quit
    SDL.Quit
  end

  def self.getTicks
    SDL.GetTicks
  end

  def self.setVideoMode(width, height, _bpp = 32, flags = 0)
    SDL::Compat.ensure_loaded
    window_flags = 0
    fullscreen = (flags & SDL::FULLSCREEN) != 0
    window_flags |= SDL::WINDOW_FULLSCREEN if fullscreen
    title_ptr = SDL::Compat.to_c_string('Down!!')
    window = SDL.CreateWindow(title_ptr, width, height, window_flags)
    SDL.raise_error('SDL_CreateWindow') if window.nil? || window.null?
    SDL.raise_error('SDL_ShowWindow') unless SDL.ShowWindow(window)
    screen = SDL::ScreenSurface.new(window, fullscreen: fullscreen)
    SDL::Compat.current_window = window
    SDL::Compat.current_screen = screen
    screen
  end

  def self.blitSurface(src, sx, sy, w, h, dst, dx, dy)
    src_rect = SDL::Compat.make_rect(sx, sy, w, h)
    dst_rect = SDL::Compat.make_rect(dx, dy, w, h)
    SDL.BlitSurface(src.surface_pointer, src_rect.pointer, dst.surface_pointer, dst_rect.pointer)
  end
end

module SDL
  module WM
    module_function

    def setCaption(title, _icon_title = nil)
      raise SDL::Error, 'Window not initialized' unless SDL::Compat.current_window
      SDL.raise_error('SDL_SetWindowTitle') unless SDL.SetWindowTitle(SDL::Compat.current_window, SDL::Compat.to_c_string(title))
    end

    def icon=(surface)
      raise SDL::Error, 'Window not initialized' unless SDL::Compat.current_window
      SDL.raise_error('SDL_SetWindowIcon') unless SDL.SetWindowIcon(SDL::Compat.current_window, surface.surface_pointer)
    end
  end
end

module SDL
  module Mouse
    module_function

    def hide
      SDL.HideCursor
    end
  end
end

module SDL
  module Key
    module_function

    MOD_LCTRL = SDL::KMOD_LCTRL
    MOD_RCTRL = SDL::KMOD_RCTRL
    MOD_CTRL = MOD_LCTRL | MOD_RCTRL
    MOD_LSHIFT = SDL::KMOD_LSHIFT
    MOD_RSHIFT = SDL::KMOD_RSHIFT
    MOD_SHIFT = MOD_LSHIFT | MOD_RSHIFT

    SPECIAL_KEYS = {
      LEFT: SDL::SDLK_LEFT,
      RIGHT: SDL::SDLK_RIGHT,
      UP: SDL::SDLK_UP,
      DOWN: SDL::SDLK_DOWN,
      RETURN: SDL::SDLK_RETURN,
      SPACE: SDL::SDLK_SPACE,
      ESCAPE: SDL::SDLK_ESCAPE,
      BACKSPACE: SDL::SDLK_BACKSPACE,
    }

    SPECIAL_KEYS.each { |name, value| const_set(name, value) }
    ('A'..'Z').each do |letter|
      const_set(letter, SDL.const_get("SDLK_#{letter}"))
    end

    def scan
      SDL.PumpEvents
    end

    def press?(keycode)
      SDL.PumpEvents
      scancode = SDL.GetScancodeFromKey(keycode, nil)
      return false if scancode.negative?
      state_ptr = SDL.GetKeyboardState(nil)
      return false if state_ptr.nil? || state_ptr.null?
      state_ptr.get_uchar(scancode) != 0
    end

    def enableKeyRepeat(*); end
    def disableKeyRepeat(*); end

    def getKeyName(keycode)
      ptr = SDL.GetKeyName(keycode)
      ptr.nil? || ptr.null? ? '' : ptr.read_string
    end
  end
end

module SDL
  module Event2
    class Base; end
    class Quit < Base; end

    class KeyDown < Base
      attr_reader :sym, :mod
      def initialize(sym, mod)
        @sym = sym
        @mod = mod
      end
    end

    module_function

    def poll
      @event_struct ||= SDL::Event.new
      while SDL.PollEvent(@event_struct)
        case @event_struct[:type]
        when SDL::EVENT_QUIT
          return Quit.new
        when SDL::EVENT_KEY_DOWN
          key = @event_struct[:key]
          return KeyDown.new(key[:key], key[:mod])
        end
      end
      nil
    end
  end
end

module SDL
  module Mixer
    extend self

    FORMAT_S8 = SDL::AUDIO_S8
    DEFAULT_GAIN = 1.0

    def open(frequency, format, channels, _chunk_size = 1024)
      return if @opened
      SDL::Compat.ensure_loaded
      SDL.raise_error('MIX_Init') unless SDL.MIX_Init
      spec = SDL::AudioSpec.new
      spec[:freq] = frequency
      spec[:format] = format
      spec[:channels] = channels
      @mixer_device = SDL.MIX_CreateMixerDevice(SDL::AUDIO_DEVICE_DEFAULT_PLAYBACK, spec.pointer)
      SDL.raise_error('MIX_CreateMixerDevice') if @mixer_device.nil? || @mixer_device.null?
      @channel_tracks = []
      @music_track = create_track
      @opened = true
    end

    def mixer_device
      @mixer_device
    end

    def allocateChannels(count)
      ensure_opened!
      destroy_channel_tracks
      @channel_tracks = Array.new(count) { create_track }
      count
    end

    def playChannel(channel, wave, loops)
      ensure_opened!
      raise ArgumentError, 'wave is nil' unless wave
      index = resolve_channel_index(channel)
      track = @channel_tracks[index]
      start_track(track, wave.pointer, loops, wave.gain)
      index
    end

    def playMusic(music, loops)
      ensure_opened!
      raise ArgumentError, 'music is nil' unless music
      start_track(@music_track, music.pointer, loops, music.gain)
    end

    def halt(channel)
      track = fetch_track(channel)
      SDL.MIX_StopTrack(track, 0)
    end

    def haltMusic
      return unless @music_track && !@music_track.null?
      SDL.MIX_StopTrack(@music_track, 0)
    end

    def pauseMusic
      return unless @music_track && !@music_track.null?
      SDL.MIX_PauseTrack(@music_track)
    end

    def resumeMusic
      return unless @music_track && !@music_track.null?
      SDL.MIX_ResumeTrack(@music_track)
    end

    def play?(channel)
      track = channel_track_or_nil(channel)
      track ? SDL.MIX_TrackPlaying(track) : false
    end

    def shutdown
      destroy_channel_tracks
      if @music_track && !@music_track.null?
        SDL.MIX_StopTrack(@music_track, 0)
        SDL.MIX_DestroyTrack(@music_track)
      end
      @music_track = nil
      if @mixer_device && !@mixer_device.null?
        SDL.MIX_DestroyMixer(@mixer_device)
      end
      @mixer_device = nil
      @opened = false
    end

    class Wave
      attr_reader :pointer, :gain

      def self.load(path)
        SDL::Mixer.ensure_opened!
        stream = SDL.IOFromFile(path.to_s, 'rb')
        SDL.raise_error('SDL_IOFromFile') if stream.nil? || stream.null?
        audio = SDL.MIX_LoadAudio_IO(SDL::Mixer.mixer_device, stream, true, true)
        SDL.raise_error('MIX_LoadAudio') if audio.nil? || audio.null?
        SDL::Compat.register_chunk(audio)
        new(audio)
      end

      def initialize(ptr)
        @pointer = ptr
        @gain = DEFAULT_GAIN
      end

      def setVolume(volume)
        normalized = [[volume.to_f, 0.0].max, 128.0].min / 128.0
        @gain = normalized
      end
    end

    class Music
      attr_reader :pointer, :gain

      def self.load(path)
        SDL::Mixer.ensure_opened!
        stream = SDL.IOFromFile(path.to_s, 'rb')
        SDL.raise_error('SDL_IOFromFile') if stream.nil? || stream.null?
        audio = SDL.MIX_LoadAudio_IO(SDL::Mixer.mixer_device, stream, true, true)
        SDL.raise_error('MIX_LoadAudio') if audio.nil? || audio.null?
        SDL::Compat.register_music(audio)
        new(audio)
      end

      def initialize(ptr)
        @pointer = ptr
        @gain = DEFAULT_GAIN
      end

      def setVolume(volume)
        normalized = [[volume.to_f, 0.0].max, 128.0].min / 128.0
        @gain = normalized
      end
    end

    def ensure_opened!
      raise SDL::Error, 'SDL::Mixer not opened' unless @opened && @mixer_device && !@mixer_device.null?
    end

    private

    def create_track
      raise SDL::Error, 'SDL::Mixer not opened' unless @mixer_device && !@mixer_device.null?
      track = SDL.MIX_CreateTrack(@mixer_device)
      SDL.raise_error('MIX_CreateTrack') if track.nil? || track.null?
      track
    end

    def destroy_channel_tracks
      return unless @channel_tracks
      @channel_tracks.each do |track|
        next if track.nil? || track.null?
        SDL.MIX_StopTrack(track, 0)
        SDL.MIX_DestroyTrack(track)
      end
      @channel_tracks = []
    end

    def resolve_channel_index(requested)
      ensure_channels_available!
      if requested == -1
        idx = available_channel_index
        SDL.raise_error('MIX_PlayChannel') if idx.nil?
        idx
      else
        fetch_channel_index(requested)
      end
    end

    def fetch_track(channel)
      track = channel_track_or_nil(channel)
      raise SDL::Error, "Invalid channel #{channel}" unless track
      track
    end

    def channel_track_or_nil(channel)
      return nil unless @channel_tracks && channel.is_a?(Integer)
      return nil if channel.negative? || channel >= @channel_tracks.length
      track = @channel_tracks[channel]
      track && !track.null? ? track : nil
    end

    def ensure_channels_available!
      raise SDL::Error, 'No mixer channels allocated' if @channel_tracks.nil? || @channel_tracks.empty?
    end

    def fetch_channel_index(index)
      raise SDL::Error, "Invalid channel #{index}" unless index.is_a?(Integer)
      ensure_channels_available!
      raise SDL::Error, "Invalid channel #{index}" if index.negative? || index >= @channel_tracks.length
      index
    end

    def available_channel_index
      @channel_tracks.each_with_index do |track, idx|
        next if track.nil? || track.null?
        next if SDL.MIX_TrackPlaying(track) || SDL.MIX_TrackPaused(track)
        return idx
      end
      nil
    end

    def start_track(track, audio_ptr, loops, gain)
      SDL.MIX_StopTrack(track, 0)
      SDL.raise_error('MIX_SetTrackAudio') unless SDL.MIX_SetTrackAudio(track, audio_ptr)
      loop_count = loops.nil? ? 0 : loops.to_i
      options = SDL.CreateProperties()
      if loops == -1
        SDL.SetNumberProperty(options, SDL::MIX_PROP_PLAY_LOOPS_NUMBER, -1)
      end
      SDL.raise_error('MIX_SetTrackLoops') unless SDL.MIX_SetTrackLoops(track, loop_count)
      SDL.raise_error('MIX_SetTrackGain') unless SDL.MIX_SetTrackGain(track, gain || DEFAULT_GAIN)
      SDL.raise_error('MIX_PlayTrack') unless SDL.MIX_PlayTrack(track, options)
      if options != nil
        SDL.DestroyProperties(options)
      end
    end
  end
end

module SDL
  module TTF
    extend self

    STYLE_NORMAL = SDL::TTF_STYLE_NORMAL
    STYLE_BOLD = SDL::TTF_STYLE_BOLD
    STYLE_ITALIC = SDL::TTF_STYLE_ITALIC

    def init
      return if @initialized
      SDL.raise_error('TTF_Init') unless SDL.TTF_Init
      @initialized = true
    end

    def open(path, size)
      init
      ptr = SDL.TTF_OpenFont(SDL::Compat.to_c_string(path), size.to_f)
      SDL.raise_error('TTF_OpenFont') if ptr.nil? || ptr.null?
      font = Font.new(ptr)
      SDL::Compat.register_font(font)
      font
    end

    class Font
      def initialize(ptr)
        @pointer = ptr
        @closed = false
      end

      def close
        return if @closed || @pointer.nil? || @pointer.null?
        SDL.TTF_CloseFont(@pointer)
        @closed = true
        SDL::Compat.unregister_font(self)
      end

      def style=(style_flags)
        SDL.TTF_SetFontStyle(@pointer, style_flags)
      end

      def drawBlendedUTF8(screen, text, x, y, r, g, b)
        render_and_blit(screen, text, x, y, r, g, b, :blended)
      end

      def drawSolidUTF8(screen, text, x, y, r, g, b)
        render_and_blit(screen, text, x, y, r, g, b, :solid)
      end

      def textSize(text)
        width_ptr = FFI::MemoryPointer.new(:int)
        height_ptr = FFI::MemoryPointer.new(:int)
        utf8 = text.to_s.encode(Encoding::UTF_8)
        SDL.raise_error('TTF_GetStringSize') unless SDL.TTF_GetStringSize(@pointer, SDL::Compat.to_c_string(utf8), utf8.bytesize, width_ptr, height_ptr)
        [width_ptr.read_int, height_ptr.read_int]
      end

      private

      def render_and_blit(screen, text, x, y, r, g, b, mode)
        utf8 = text.to_s.encode(Encoding::UTF_8)
        color = SDL::Color.new
        color[:r] = r
        color[:g] = g
        color[:b] = b
        color[:a] = 255
        surface_ptr = if mode == :solid
                        SDL.TTF_RenderText_Solid(@pointer, SDL::Compat.to_c_string(utf8), utf8.bytesize, color)
                      else
                        SDL.TTF_RenderText_Blended(@pointer, SDL::Compat.to_c_string(utf8), utf8.bytesize, color)
                      end
        SDL.raise_error('TTF_RenderText') if surface_ptr.nil? || surface_ptr.null?
        surface = SDL::Surface.wrap(surface_ptr, managed: false)
        begin
          screen.put(surface, x, y)
        ensure
          SDL.DestroySurface(surface_ptr)
        end
      end
    end
  end
end
