require 'fileutils'

# 流程清單：讀寫 modraup/MD/流程清單_<名稱>.md。面板和 Claude 用同一份檔案，所以每次寫入前都重新讀。
module ScriptRunner
  class Flow
    PREFIX = '流程清單_'
    ITEM = /\A(\s*)([-*]) \[([ xX])\]\s+(.*?)\s*\z/
    SIDE = /side\s*job/i

    def initialize(dir, picked = '', &remember)
      @dir = dir
      @picked = Kit.u(picked.to_s)
      @remember = remember
    end

    # 清單檔 { 名稱 => 路徑 }，最近改過的在前
    def files
      return {} unless File.directory?(@dir)
      list = Dir.children(@dir).map { |n| [nfc(n)[/\A#{PREFIX}(.+)\.md\z/, 1], File.join(@dir, n)] }
      list.select { |k, f| k && File.file?(f) && !File.symlink?(f) }.sort_by { |_, f| -File.mtime(f).to_f }.to_h
    end

    def pick(name)
      raise '找不到這份流程清單' unless files.key?(nfc(name))
      @picked = nfc(name)
      @remember.call(@picked) if @remember
    end

    # 目前這一份的路徑：選過的優先，選過的已不在就用最近改過的
    def path
      all = files
      all[nfc(@picked)] || all.values.first
    end

    def view
      all = files
      f = all[nfc(@picked)] || all.values.first
      return { :files => [] } unless f
      st = File.stat(f)
      key = [f, st.mtime.to_f, st.size]
      @seen, @data = key, parse(read(f)) unless @seen == key
      { :files => all.keys, :name => all.key(f), :file => "MD/#{nfc(File.basename(f))}" }.merge(@data)
    rescue SystemCallError
      { :files => all ? all.keys : [] } # 檔案正在被改寫，下次再讀
    rescue RuntimeError => e
      { :files => all.keys, :name => all.key(f), :error => e.message }
    end

    # 勾選或取消。line、text 是畫面上看到的那一項；檔案已被改過時用文字找，找不到唯一一項就不改
    def check(name, line, text, done)
      edit(name) do |rows|
        hit = ->(i) { rows[i] && (m = rows[i].chomp.match(ITEM)) && m[4] == text }
        n = hit.call(line) ? line : (0...rows.size).select(&hit)
        n = n.size == 1 ? n[0] : raise('清單剛被改過，請看更新後的內容再按一次') if n.is_a?(Array)
        rows[n] = rows[n].sub(/\[[ xX]\]/, done ? '[x]' : '[ ]')
      end
    end

    # 插進來的工作寫到「## Side job」最後，並註明是主線做到哪一項時插入的
    def add(name, text)
      text = text.to_s.gsub(/\s+/, ' ').strip[0, 300]
      raise '請先寫要做什麼' if text.empty?
      edit(name) do |rows|
        now = parse(rows.join)[:now]
        text += "（從「#{now[:text].gsub(/\*\*|`/, '')[0, 30]}」插入）" if now
        eol = rows[0].to_s.end_with?("\r\n") ? "\r\n" : "\n"
        rows[-1] += eol if rows.any? && !rows[-1].end_with?("\n")
        head = rows.index { |l| l =~ /\A##\s/ && l =~ SIDE }
        unless head
          rows.push(eol, "## Side job#{eol}")
          head = rows.size - 1
        end
        stop = (head + 1...rows.size).find { |i| rows[i] =~ /\A##?\s/ } || rows.size
        stop -= 1 while stop > head + 1 && rows[stop - 1].strip.empty?
        rows.insert(stop, "- [ ] #{text}#{eol}")
      end
    end

    # 給 Claude 的一行現況
    def brief
      v = view
      return unless v[:sections]
      side = v[:sections].select { |s| s[:side] }.flat_map { |s| s[:items] }.count { |i| !i[:done] }
      "流程清單：#{v[:file]}（完成 #{v[:done]}／#{v[:total]}；目前：#{v[:now] ? v[:now][:text] : '全部完成'}#{side > 0 ? "；side job 未完 #{side} 項" : ''}）"
    end

    private

    def nfc(text)
      Kit.u(text).unicode_normalize
    rescue LoadError
      Kit.u(text)
    end

    def read(file)
      s = File.read(file, :mode => 'rb:BOM|UTF-8')
      raise '流程清單不是 UTF-8 編碼，不能讀' unless s.valid_encoding?
      s
    end

    def edit(name)
      f = files[nfc(name)] or raise '找不到這份流程清單'
      rows = read(f).lines
      yield rows
      tmp = "#{f}.tmp"
      File.binwrite(tmp, rows.join)
      File.chmod(File.stat(f).mode & 0o777, tmp)
      File.rename(tmp, f)
    end

    # 進度只算主線；:now 是主線第一個還沒做的
    def parse(text)
      title = ''
      sections = []
      text.lines.each_with_index do |l, i|
        l = l.chomp
        if l =~ /\A#\s+(.+)/ then title = $1.strip if title.empty?
        elsif l =~ /\A##+\s+(.+)/ then sections << { :title => $1.strip, :side => $1 =~ SIDE ? true : false, :items => [] }
        elsif (m = l.match(ITEM))
          sections << { :title => '', :side => false, :items => [] } if sections.empty?
          sections.last[:items] << { :line => i, :text => m[4], :done => m[3] != ' ', :depth => [m[1].gsub("\t", '  ').size / 2, 3].min }
        end
      end
      main = sections.reject { |s| s[:side] }.flat_map { |s| s[:items] }
      { :title => title, :sections => sections.reject { |s| s[:items].empty? }, :done => main.count { |x| x[:done] }, :total => main.size, :now => main.find { |x| !x[:done] } }
    end
  end
end
