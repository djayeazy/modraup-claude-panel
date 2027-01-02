require 'digest'
require 'fileutils'
require 'json'
require 'tmpdir'

# 檢查與下載面板的新版。只連自己的 GitHub 儲存庫，不送出模型、對話或使用者資料。
# 下載後核對指紋與內容，再交給 ModraUp 自己的安裝功能；不直接改外掛資料夾。不含介面。
module ScriptRunner
  # 個人設定，存在 modraup/設定.json，更新面板不會洗掉。檔案壞掉時停止，不要當成沒有設定
  module Settings
    FILE = File.join(BASE, '設定.json')

    class << self
      def all
        return {} unless File.file?(FILE)
        d = JSON.parse(File.read(FILE, :mode => 'r:BOM|UTF-8'))
        d.is_a?(Hash) ? d : raise(JSON::ParserError)
      rescue JSON::ParserError
        raise Kit::Stop, 'modraup/設定.json 的格式不對，請修正，或刪掉後重新設定'
      end

      def [](key)
        all[key]
      end

      def []=(key, value)
        d = all.merge(key => value)
        File.write("#{FILE}.tmp", JSON.pretty_generate(d))
        File.rename("#{FILE}.tmp", FILE)
      end
    end
  end

  # 介面檔與提示詞。安裝新版後、重開前，程式還是舊的，所以先把舊的檔案內容留在記憶體
  module Asset
    class << self
      def read(path)
        (@held && @held[path]) || File.read(path, :encoding => 'UTF-8')
      end

      def hold!
        @held ||= Dir[File.join(ROOT, '*.{html,md}')].map { |f| [f, File.read(f, :encoding => 'UTF-8')] }.to_h
      end
    end
  end

  class Update
    REPO = 'djayeazy/modraup-claude-panel'
    API = "https://api.github.com/repos/#{REPO}/releases/latest"
    MAX = 20_000_000
    DAY = 86_400
    # 安裝檔裡只能有這些
    ENTRY = %r{\Amodraup_script_runner(?:\.rb|/|/LICENSE|/[A-Za-z0-9_]+\.(?:rb|html|md|svg))\z}
    NEED = %w[modraup_script_runner.rb modraup_script_runner/main.rb modraup_script_runner/panel.html modraup_script_runner/prompt.md].freeze

    attr_reader :state, :text

    # fetch：測試時換掉下載；回傳行程編號
    def initialize(dir = File.join(BASE, 'update'), version = VERSION, home = File.dirname(ROOT), fetch = nil)
      @dir = dir
      @version = version
      @home = home
      @fetch = fetch || method(:curl)
      @state = :idle
      @text = ''
    end

    def busy?
      !@pid.nil?
    end

    def auto?
      Settings['自動檢查新版'] != false
    end

    # 開面板時呼叫，一天最多查一次；失敗不打擾
    def auto
      last = File.join(@dir, 'last.txt')
      return if busy? || @state != :idle || !auto? || (File.file?(last) && Time.now - File.mtime(last) < DAY)
      check(true)
    end

    def check(quiet = false)
      return if busy? || @state == :done
      FileUtils.mkdir_p(@dir)
      File.write(File.join(@dir, 'last.txt'), Time.now.to_s)
      @quiet = quiet
      go(API, 'latest.json', :checking, '正在檢查新版…')
    end

    def download
      return if busy? || @state != :found
      @quiet = false
      go(@found[:url], @found[:file], :loading, "正在下載 v#{@found[:version]}…")
    end

    # 由計時器呼叫；狀態有變時回傳 true
    def poll
      return false unless busy?
      pid, st = begin
        Process.waitpid2(@pid, Process::WNOHANG)
      rescue Errno::ECHILD
        [@pid, nil]
      end
      return false unless pid
      @pid = nil
      was = @state
      begin
        raise Kit::Stop, '連不上 GitHub，請確認網路後再試' unless st && st.success? && File.file?(@file)
        was == :checking ? read_latest : verify
      rescue Kit::Stop, SystemCallError => e
        failed(e.message, was)
      end
      true
    end

    # 這一版不要再提醒
    def skip
      return if busy?
      Settings['略過的版本'] = @found[:version] if %i[found ready].include?(@state)
      @state = :idle
      @text = ''
    end

    # 交給 ModraUp 安裝；沒有這個功能就打開檔案位置，由使用者在擴充功能管理員選
    def install
      return unless @state == :ready
      place(@file, @found[:version])
    end

    # 可以退回的版本 [版本, 檔案]：最近備份、和目前不同的那一版
    def back
      Dir[File.join(@dir, 'backup_v*.rbz')].sort_by { |f| File.mtime(f) }.reverse.map { |f| [File.basename(f)[/\Abackup_v([\d.]+)_/, 1], f] }.find { |v, _| v && v != @version }
    end

    def restore
      v, f = back
      raise Kit::Stop, '沒有可以退回的版本' unless f
      raise Kit::Stop, '正在下載，請等完成再退回' if busy?
      inspect_file(f, v)
      place(f, v)
      # 退回後不要馬上又提醒剛退掉的這一版
      Settings['略過的版本'] = @version
    end

    def reveal
      system('/usr/bin/open', '-R', @file) if @file && File.file?(@file)
    end

    # 外掛資料夾裡目前的版本；和執行中的不同，表示已裝好、等重開
    def on_disk
      File.read(File.join(@home, 'modraup_script_runner.rb'), :encoding => 'UTF-8')[/VERSION = '([\d.]+)'/, 1]
    rescue SystemCallError
      nil
    end

    def view
      settle if @state == :manual
      b = back
      { :state => @state, :text => @text, :version => @found && @found[:version], :note => @found && @found[:note], :back => b && b[0], :auto => auto? }
    rescue Kit::Stop => e
      { :state => :error, :text => e.message, :auto => false }
    end

    private

    def go(url, name, state, text)
      FileUtils.mkdir_p(@dir)
      @file = File.join(@dir, name)
      File.delete(@file) if File.file?(@file)
      @state = state
      @text = text
      @pid = @fetch.call(url, @file)
    end

    # 只准 https，轉址後也是；-q 不讀使用者的 curl 設定
    def curl(url, file)
      Process.spawn('/usr/bin/curl', '-q', '-fsSL', '--proto', '=https', '--proto-redir', '=https', '--connect-timeout', '10', '--max-time', '120',
                    '--max-filesize', MAX.to_s, '-A', 'modraup-claude-panel', '-o', file, url, :in => File::NULL, :out => File::NULL, :err => File::NULL)
    end

    def failed(text, was)
      # 自動檢查失敗不打擾；下載失敗可以再按一次
      @state = was == :loading ? :found : @quiet ? :idle : :error
      @text = @state == :idle ? '' : text
    end

    def newer?(a, b)
      (a.split('.').map(&:to_i) <=> b.split('.').map(&:to_i)) > 0
    end

    def read_latest
      d = JSON.parse(File.read(@file, :encoding => 'UTF-8'))
      tag = d['tag_name'].to_s
      v = tag[/\Av(\d+\.\d+\.\d+)\z/, 1]
      unless v && !d['draft'] && !d['prerelease'] && newer?(v, @version)
        @state = @quiet ? :idle : :latest
        return @text = @quiet ? '' : "目前 v#{@version} 已經是最新版"
      end
      return @state = :idle if @quiet && Settings['略過的版本'] == v
      name = "modraup_claude_panel_v#{v.tr('.', '_')}.rbz"
      a = (d['assets'] || []).find { |x| x['name'] == name } or raise Kit::Stop, "v#{v} 還沒有安裝檔，請晚點再試"
      url = "https://github.com/#{REPO}/releases/download/#{tag}/#{name}"
      sha = a['digest'].to_s[/\Asha256:(\h{64})\z/, 1]
      raise Kit::Stop, "v#{v} 的下載資料不完整，為了安全不下載" unless a['browser_download_url'] == url && sha && a['size'].to_i.between?(1, MAX)
      @found = { :version => v, :url => url, :file => name, :sha => sha, :note => d['body'].to_s[0, 3000] }
      @state = :found
      @text = ''
    rescue JSON::ParserError, NoMethodError, TypeError
      raise Kit::Stop, 'GitHub 回傳的內容看不懂，請晚點再試'
    end

    def verify
      unless Digest::SHA256.file(@file).hexdigest == @found[:sha]
        File.delete(@file)
        raise Kit::Stop, '下載的檔案和 GitHub 上的不一致，已刪除，沒有安裝。請再試一次'
      end
      inspect_file(@file, @found[:version])
      @state = :ready
      @text = ''
    end

    # 內容只能是面板自己的檔案，版本要對，每個程式檔語法要正確。解開到暫存資料夾檢查，不執行
    def inspect_file(rbz, version)
      list = IO.popen(['/usr/bin/unzip', '-Z1', rbz], :err => File::NULL, &:read).to_s.lines.map(&:chomp)
      bad = list.reject { |n| n =~ ENTRY }
      raise Kit::Stop, "安裝檔裡有不該有的檔案（#{bad.first.to_s[0, 60]}），沒有安裝" if bad.any? || list.uniq.size != list.size
      raise Kit::Stop, '安裝檔不完整，沒有安裝' unless (NEED - list).empty?
      Dir.mktmpdir do |tmp|
        raise Kit::Stop, '安裝檔解不開，沒有安裝' unless system('/usr/bin/unzip', '-qq', rbz, '-d', tmp, :in => File::NULL, :out => File::NULL, :err => File::NULL)
        all = list.reject { |n| n.end_with?('/') }.map { |n| File.join(tmp, n) }
        raise Kit::Stop, '安裝檔裡有捷徑或特殊檔案，沒有安裝' unless all.all? { |f| File.lstat(f).file? }
        got = File.read(File.join(tmp, NEED[0]), :encoding => 'UTF-8')[/VERSION = '([\d.]+)'/, 1]
        raise Kit::Stop, "安裝檔的版本是 #{got || '不明'}，應該是 #{version}，沒有安裝" unless got == version
        all.select { |f| f.end_with?('.rb') }.each do |f|
          RubyVM::InstructionSequence.compile(File.read(f, :encoding => 'UTF-8'))
        rescue SyntaxError
          raise Kit::Stop, "#{File.basename(f)} 在這個版本的 ModraUp 不能用，沒有安裝"
        end
      end
    end

    # 把目前的外掛打包留底，之後可以退回
    def backup
      out = File.join(@dir, "backup_v#{@version}_#{Time.now.strftime('%Y%m%d_%H%M%S')}.rbz")
      ok = system('/usr/bin/zip', '-qrX', out, 'modraup_script_runner.rb', 'modraup_script_runner', '-x', '*.DS_Store', :chdir => @home, :in => File::NULL, :out => File::NULL, :err => File::NULL)
      raise Kit::Stop, '目前版本備份失敗，沒有安裝新版' unless ok && File.size?(out)
    end

    def place(file, version)
      @file = file
      @target = version
      # 已經換過檔、還沒重開時，資料夾裡的不是執行中的版本，不能當成它來備份
      backup if on_disk == @version && Dir[File.join(@dir, "backup_v#{@version}_*.rbz")].empty?
      Asset.hold!
      if Sketchup.respond_to?(:install_from_archive)
        begin
          Sketchup.install_from_archive(file)
        rescue Interrupt
          raise Kit::Stop, '你取消了安裝，目前版本沒有變'
        rescue StandardError => e
          @why = "ModraUp 沒有裝成功（#{e.message}）。"
        end
        return if settle
      end
      @state = :manual
      @text = "#{@why}v#{version} 已下載並檢查完成。請先存模型，再到 ModraUp 的擴充功能管理員安裝這個檔案：#{File.basename(file)}"
      @why = nil
      reveal
    end

    def settle
      return false unless @target && on_disk == @target
      @state = :done
      @text = "v#{@target} 已裝好。請先存模型，再重開 ModraUp 才會生效"
      true
    end
  end
end
