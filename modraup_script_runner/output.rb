# 輸出窗：收集腳本輸出與 Ruby 主控台的文字，交給面板右側顯示。不含介面。
module ScriptRunner
  class Output
    MAX = 3000

    attr_reader :entries

    def initialize
      @entries = []
      @pending = []
      @mute = 0
    end

    # kind：script（腳本輸出）、stdout、stderr、mark（開始／結束標記）
    def add(kind, text)
      return if @mute > 0 || text.nil?
      s = text.to_s.dup.force_encoding('UTF-8').scrub('?')
      return if s.empty?
      e = { 'k' => kind, 't' => Time.now.strftime('%H:%M:%S'), 's' => s }
      @entries << e
      @entries.shift(@entries.size - MAX) if @entries.size > MAX
      @pending << e
      @pending.shift(@pending.size - MAX) if @pending.size > MAX
      nil
    end

    # 取出尚未送到面板的部分
    def take
      out = @pending
      @pending = []
      out
    end

    def clear
      @entries.clear
      @pending.clear
    end

    # 期間的主控台輸出不收（避免同一段文字出現兩次）
    def mute
      @mute += 1
      yield
    ensure
      @mute -= 1
    end
  end

  # 包住 $stdout／$stderr：照常寫到 ModraUp 主控台，同時抄一份給輸出窗
  class Tee
    def initialize(io, kind, sink)
      @io = io
      @kind = kind
      @sink = sink
    end

    def write(*a)
      r = @io.write(*a)
      @sink.call(@kind, a.join)
      r
    end

    def print(*a)
      write(a.join)
      nil
    end

    def puts(*a)
      lines = a.empty? ? ["\n"] : a.flatten.map { |x| s = x.nil? ? '' : x.to_s; s.end_with?("\n") ? s : "#{s}\n" }
      write(lines.join)
      nil
    end

    def <<(x)
      write(x.to_s)
      self
    end

    def flush
      @io.flush if @io.respond_to?(:flush)
      self
    end

    def sync
      @io.respond_to?(:sync) ? @io.sync : true
    end

    def sync=(v)
      @io.sync = v if @io.respond_to?(:sync=)
    end

    def tty?
      false
    end

    def method_missing(name, *a, &b)
      @io.respond_to?(name) ? @io.send(name, *a, &b) : super
    end

    def respond_to_missing?(name, priv = false)
      @io.respond_to?(name, priv) || super
    end

    def self.install(sink)
      $stdout = new($stdout, 'stdout', sink) unless $stdout.is_a?(Tee)
      $stderr = new($stderr, 'stderr', sink) unless $stderr.is_a?(Tee)
    end
  end
end
