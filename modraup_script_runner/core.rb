# 核心：佇列、執行、紀錄。不含介面，可單獨測試。
require 'fileutils'
require 'stringio'
require 'json'
require 'digest'
require File.join(File.dirname(File.expand_path(__FILE__)), 'lib.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'pipes.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'faces.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'items.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'struct.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'overlay.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'undo.rb')

module ScriptRunner
  # 資料放哪裡：modraup/ruby/ 裡已有 drafts 就用 ruby/（使用者把資料集中在那裡），否則用 modraup/
  def self.data_dir(home)
    top = File.join(home, 'Documents', 'modraup')
    sub = File.join(top, 'ruby')
    File.directory?(File.join(sub, 'drafts')) ? sub : top
  end

  BASE = data_dir(File.expand_path('~')) unless const_defined?(:BASE, false)
  DIRS = %w[queue done skipped log].map { |d| [d.to_sym, File.join(BASE, d)] }.to_h unless const_defined?(:DIRS, false)

  DRAFTS = File.join(BASE, 'drafts') unless const_defined?(:DRAFTS, false)

  # 腳本的執行環境：各腳本變數互不干擾，只攔截自己的輸出，不更動全域 $stdout
  class Sandbox
    # 腳本裡的 MK 就是共用函式庫；常數放在這裡，只有腳本看得到
    MK = Kit

    def initialize(out)
      @__out = out
      @__sent = 0
    end

    def puts(*a)
      Kit.early!
      @__out.puts(*a)
      __live
    end

    def print(*a)
      Kit.early!
      @__out.print(*a)
      __live
    end

    def p(*a)
      Kit.early!
      a.each { |x| @__out.puts(x.inspect) }
      __live
      a.size > 1 ? a : a.first
    end

    # 新印出的部分立刻交給輸出窗
    def __live
      s = @__out.string
      chunk = s.byteslice(@__sent, s.bytesize - @__sent)
      @__sent = s.bytesize
      Core.live(chunk) unless chunk.nil? || chunk.empty?
      nil
    end

    # 空白的變數範圍；用字串 instance_eval 會讓腳本看得到、改得到執行器自己的變數（如 out、status）
    def __binding
      binding
    end
  end

  module Core
    MODIFY = /start_operation|erase_entities|\.erase!|add_(group|face|instance|circle|line|edges)|make_unique|transform_entities|pushpull|\bMK\.(op|try_op|pack_blocks|merge_tris|merge_hidden|struct_split|clean_pipes|rebuild|set_layer|restore_layer|mark|box)\b|\.(layer|material|back_material|visible|hidden|transformation)\s*=(?![=~])|\.(transform!|reverse!|explode|set_attribute)\b|layers\.add\b/
    DRAFT_MAX = 500_000
    PARAM = /\A#\s*參數\s*[：:]\s*(.+)\z/
    MODEL = /\A#\s*模型\s*[：:]\s*(\S+)/
    GUARD = /\bMK\.guard!(?:[ (]\s*['"]([^'"]+)['"])?/
    # 開頭寫「# 模式：試算」：平常執行都是試算並取消，使用者同意後才正式執行
    TRIAL = /\A#\s*模式\s*[：:]\s*試算\s*\z/
    RAW_OP = /\b(start|commit|abort)_operation\b/
    # 會分段執行的腳本，中途可以停止
    PACED = /\bMK\.each_step\b|\bMK\.merge_hidden\b[^\n]*(?:\{|\bdo)\s*\|/
    # 曾經把模型改壞的寫法，卡片上提醒
    RISKY = { /\.explode\b/ => '用了炸開（explode），相鄰的面可能併在一起', /\bpushpull\b/ => '用了推拉（pushpull），牆面可能被拉破',
              /\btransform_entities\b/ => '用了 transform_entities，只搬部分面時會把旁邊的面拉歪' }.freeze
    # 會動到電腦的寫法（檔案、程式、網路、面板本身）。只比對文字，刻意隱藏的寫法擋不住
    PC = /\b(?:FileUtils|Pathname|Tempfile|Open3|PTY|Process|Socket|TCPSocket|UDPSocket|TCPServer|Net::|OpenURI|URI|Fiddle|Kernel|IO|ENV|ObjectSpace|Dir|ScriptRunner|WeiLayers)\b
      |\bFile\s*(?:\.|::)\s*(?!(?:basename|extname|dirname|join|exist\?|file\?)(?!\w))\w
      |(?<![.\w:@$'"])(?:system|exec|spawn|fork|syscall|open|eval|load|trap|at_exit|binding|require_relative)\b(?=\s*[(\s]\s*['"(\w\[%])
      |(?<![.\w:@$'"])require\b(?!\s*\(?\s*['"](?:json|set)['"])
      |`[^`\n]+`|%x[({\[<!|]
      |\.\s*(?:instance_eval|class_eval|module_eval|const_get|binding)\b
      |\bUI\s*\.\s*openURL|\bSketchup\s*::\s*Http|\bSketchup\s*\.\s*(?:open_file|file_new|quit|send_action|write_default|load|require)\b
      |\.\s*(?:save|save_as|save_copy|export|import|write_image|save_thumbnail)\b/x
    # 腳本自己要求在最外層執行（在群組裡就停止）；只是讀取 active_path 的不算
    AT_ROOT = /\b(?:raise|stop!)[^\n]*\b(?:if|unless)\b[^\n]*\.active_path\b(?!\s*=[^=])/
    STOPPED = /\A\s*(停止|未完成)/

    class << self
      attr_reader :history
      attr_accessor :live_hook

      # 腳本每印一段就呼叫；輸出窗出錯不可影響腳本
      def live(text)
        @live_hook.call(text) if @live_hook
      rescue StandardError
        nil
      end

      def setup
        (DIRS.values + [DRAFTS]).each { |d| FileUtils.mkdir_p(d) }
        @history ||= []
        @trials = {}
        @job = nil
        @busy = false
      end

      def busy?
        @busy
      end

      # 待執行清單。只收第一層、已寫完的一般 .rb 檔；id 含內容雜湊，檔案一改 id 就不同
      def waiting
        Dir.children(DIRS[:queue]).select { |n| n.end_with?('.rb') && !n.start_with?('.') }.sort.map { |n| item(File.join(DIRS[:queue], n)) }.compact
      end

      def item(path)
        st = File.lstat(path)
        return unless st.file? && st.size > 0 && Time.now - st.mtime >= 1
        src = File.read(path, :mode => 'r:BOM|UTF-8')
        return { :id => Digest::SHA256.hexdigest(path)[0, 16], :path => path, :name => File.basename(path), :note => '檔案不是 UTF-8 編碼，不能執行', :mode => 'bad', :src => '' } unless src.valid_encoding?
        notes, body = src.lines.partition { |l| l.strip.start_with?('#') }
        code = body.join
        { :id => Digest::SHA256.hexdigest("#{path}\0#{src}")[0, 16], :path => path, :name => File.basename(path),
          :note => header(src), :desc => about(src), :time => st.mtime.strftime('%Y-%m-%d %H:%M:%S'), :mode => code =~ MODIFY ? 'modify' : 'read', :src => src }.merge(needs(notes.map(&:strip), code))
      rescue SystemCallError
        nil # 讀取途中被移走
      end

      # 展開後的完整說明：開頭註解前 4 行
      def header(src)
        src.lines.map(&:strip).take_while { |l| l.start_with?('#') || l.empty? }.reject(&:empty?).first(4).map { |l| l.sub(/\A#+\s*/, '') }.join("\n")
      end

      # 清單第二行的說明：開頭註解裡第一句不是檔名、模式、參數、模型的文字
      def about(src)
        src.lines.map(&:strip).take_while { |l| l.empty? || l.start_with?('#') }.map { |l| l.sub(/\A#+\s*/, '') }
           .find { |l| !l.empty? && l !~ /\A(檔名|模式|參數|模型)\s*[：:]|\A-\*-|\A(en)?coding:|\Afrozen_string_literal:/ }.to_s[0, 200]
      end

      # 執行過的腳本說明；選單指令沒有腳本檔，用選單的說明
      def about_run(name, moved)
        return { :desc => Tools.about(name) } unless File.file?(moved)
        src = File.read(moved, :mode => 'r:BOM|UTF-8')
        src.valid_encoding? ? { :desc => about(src), :note => header(src) } : {}
      rescue SystemCallError
        {}
      end

      # 腳本自己寫明的條件：target 模型檔名開頭、root 要在最外層執行、params 可調整的參數 [[名稱, 預設值]]
      def needs(notes, code)
        guard = code.match(GUARD)
        target = (guard && (guard[1] || (Kit.prefix rescue nil))) || notes.map { |l| l[MODEL, 1] }.compact.first
        line = notes.map { |l| l[PARAM, 1] }.compact.first.to_s
        params = line.split(/[｜|]/).map { |x| x.split(/[=＝]/, 2).map(&:strip) }.select { |k, v| v && !k.empty? }.first(6)
        trial = notes.any? { |l| l =~ TRIAL }
        risky = RISKY.select { |k, _| code =~ k }.values
        risky.unshift('會修改模型，但沒有先試算') if code =~ MODIFY && !trial
        { :risky => risky, :pc => code =~ PC ? true : false, :target => target, :root => !guard.nil? || code =~ AT_ROOT ? true : false, :params => params, :trial => code =~ MODIFY && trial ? true : false,
          :paced => code =~ PACED ? true : false }
      end

      # drafts 裡的腳本內容；只收 drafts 第一層的一般 .rb 檔，讀不到回傳 nil
      def draft(name)
        path = File.join(DRAFTS, File.basename(name.to_s))
        return unless draft_path?(path)
        st = File.lstat(path)
        return unless st.file? && st.size.between?(1, DRAFT_MAX)
        src = File.read(path, :mode => 'r:BOM|UTF-8')
        src if src.valid_encoding?
      rescue SystemCallError
        nil
      end

      def draft_path?(path)
        full = File.expand_path(path.to_s, BASE)
        File.dirname(full) == DRAFTS && full.end_with?('.rb') && !File.symlink?(DRAFTS) && !File.symlink?(full)
      end

      # 被新版取代的待執行腳本移到 skipped，不留紀錄
      def withdraw(id)
        it = find(id)
        move(it[:path], :skipped) if it
      end

      # 把對話產生的腳本放進佇列；同名時加流水號
      def enqueue(name, src)
        base = name.to_s.sub(/\.rb\z/i, '').gsub(%r{[/\\:*?"<>|\x00-\x1f]}, '_').gsub(/\A\.+/, '').strip[0, 60]
        base = '腳本' if base.empty?
        path = File.join(DIRS[:queue], "#{base}.rb")
        n = 1
        path = File.join(DIRS[:queue], "#{base}_#{n += 1}.rb") while File.exist?(path)
        File.write("#{path}.tmp", src)
        File.utime(Time.now - 2, Time.now - 2, "#{path}.tmp")
        File.rename("#{path}.tmp", path)
        item(path)
      end

      def find(id)
        waiting.find { |x| x[:id] == id }
      end

      def skip(id)
        it = find(id) or return missing
        moved = move(it[:path], :skipped)
        record(it[:name], moved, 'skipped', '使用者選擇不執行', 0)
      end

      # 試算成功、可以正式執行的腳本：{ id => { :model, :values, :ok } }，:ok 表示目前還是同一個模型
      def trials
        path = model_path
        @trials.map { |id, t| [id, { :model => File.basename(t[:model]), :values => t[:values], :ok => t[:model] == path, :steps => t[:steps] }] }.to_h
      end

      # 使用者同意正式執行：用試算時的同一份內容放回佇列，並只放行這一次。回傳 [佇列項目, 試算時的參數]
      def approve(id)
        t = @trials[id] or raise Kit::Stop, '模型已被其他腳本改過，或面板重開過，請重新試算'
        raise Kit::Stop, "試算時的模型是「#{File.basename(t[:model])}」，和現在不同，請重新試算" unless t[:model] == model_path
        it = enqueue(t[:name], t[:src])
        @real = it[:id]
        [it, t[:values]]
      end

      def model_path
        m = Sketchup.active_model
        m ? m.path.to_s : ''
      end

      # 執行一支。先移到 done 再執行，任何情況都不會重跑同一個檔案。
      # 有「# 模式：試算」的一律試算；real 為真且剛由 approve 放行的才正式執行
      # paced 為真時，有 MK.each_step 的腳本只跑完本文就回傳狀態 'running'，之後由呼叫的人重複呼叫 advance；否則一次做完
      def run(id, values = {}, real = false, paced = false)
        alone do
          it = find(id)
          next missing unless it
          next result('error', it[:note]) if it[:mode] == 'bad'
          params = fill(it[:params], values)
          real &&= @real == id
          @real = nil
          trial = it[:trial] && !real
          next result('error', '「# 模式：試算」的腳本，修改要放在 MK.op 裡，不能自己寫 start_operation') if it[:trial] && it[:src].lines.reject { |l| l.strip.start_with?('#') }.join =~ RAW_OP
          moved = move(it[:path], :done)
          # 模型一被改過，之前的試算就不算數
          @trials.clear if it[:mode] == 'modify' && !trial
          after = lambda do |r|
            if trial
              r[:status] == 'ok' ? @trials[id] = { :name => it[:name], :src => it[:src], :values => params, :model => model_path, :steps => Kit.planned } : @trials.delete(id)
              @history.first[:id] = id if r[:status] == 'ok'
            end
            # 唯讀與試算可以從「腳本與紀錄」再跑一次
            @history.first.merge!(it.slice(:params, :root, :target, :paced, :pc)).merge!(:sid => id, :key => File.basename(moved), :values => params, :mode => it[:mode], :again => it[:mode] == 'read' || trial ? true : false)
            r.merge(:mode => it[:mode])
          end
          perform(it[:name], moved, params, it[:trial] ? (trial ? 'trial' : 'real') : nil, paced, after) do |box|
            job = lambda { eval(it[:src], box.__binding, moved, 1) }
            trial ? Kit.rehearse(&job) : job.call
          end
        end
      end

      # 分段執行的下一批：做到超過 budget 秒就先回傳，讓面板有機會更新。做完回傳和 run 相同的結果
      def advance(budget = 0.3)
        job = @job
        return result('error', '沒有分段執行中的腳本') unless job
        why = interrupted(job)
        guard(job) { Kit.stop!(why) } if why
        t = Time.now
        # 每次至少做一段
        while more?(job)
          step(job)
          break if Time.now - t >= budget
        end
        if more?(job)
          job[:size] = size
          return result('running', '')
        end
        @job = nil
        close(job)
      rescue StandardError => e
        @job = Kit.out = nil
        result('error', "執行器內部錯誤：#{e.class} #{e.message}")
      ensure
        @busy = false unless @job
      end

      # 使用者按停止：做完目前這一段後停下來
      def halt
        @job[:halt] = true if @job
      end

      # 分段執行的進度；不是分段執行時為 nil。:text 是最後幾行輸出
      def progress
        return unless @job
        text = @job[:out].string.dup.force_encoding('UTF-8').scrub('?')
        Kit.progress.merge(:stopping => @job[:halt] ? true : false, :text => text.lines.last(8).map { |l| l.chomp[0, 200] }.join("\n"))
      end

      # 只收腳本有宣告的參數；沒填就用預設值
      def fill(decl, values)
        given = values.is_a?(Hash) ? values : {}
        (decl || []).map { |k, v| [k, (x = given[k].to_s.strip[0, 200]).empty? ? v : x] }.to_h
      end

      # 選單指令：和腳本用同一套輸出、狀態與紀錄，只是沒有腳本檔
      # paced 和 run 相同：有分段時回傳 'running'，之後重複呼叫 advance
      def tool(name, paced = false, &blk)
        alone do
          @trials.clear
          perform(name, "#{Time.now.strftime('%Y%m%d_%H%M%S_%L')}_#{name.gsub(%r{[/\\:\s]+}, '')}.rb", {}, nil, paced, &blk)
        end
      end

      # 復原會改變模型，之前的試算不再算數
      def stale!
        @trials.clear
      end

      # 執行紀錄，只有目前能整次退回的那一筆 :undo 為 true
      def rows
        now = Undo.mark
        # 已用「復原」退掉其中幾步時，還剩幾步就顯示幾步
        (@history || []).map { |r| r[:step] ? r.merge(:undo => Undo.last?(r, now) && r[:step][1] <= Undo::LIMIT, :deep => r[:step][1] > Undo::LIMIT, :left => Undo.left(r, now)) : r }
      end

      # 可以整次退回的紀錄；key 是執行編號
      def undoable(key)
        row = @history.find { |r| r[:step] && r[:step][0] == key }
        raise Kit::Stop, '找不到這次執行的紀錄' unless row
        raise Kit::Stop, '這次執行之後模型又被改過，或已經復原，不能整次退回' unless Undo.last?(row)
        raise Kit::Stop, "這次執行共 #{row[:step][1]} 步，ModraUp 只能復原最近 #{Undo::LIMIT} 步，退到一半模型會停在中間。請不要存檔，重新開啟執行前的檔案或備份" if row[:step][1] > Undo::LIMIT
        row
      end

      # 紀錄裡唯讀或試算的那一筆，連同當時執行的內容；key 是 done 裡的檔名
      def again(key)
        row = @history.find { |r| r[:again] && r[:key] == key } or raise Kit::Stop, '找不到這筆紀錄，或這支會修改模型，不能從紀錄再跑'
        file = File.join(DIRS[:done], row[:key])
        raise Kit::Stop, 'done 裡已沒有這支腳本' unless File.file?(file)
        [row, File.read(file, :mode => 'r:BOM|UTF-8')]
      end

      # 按一次「復原」退掉的是面板做的哪一步；was、now 是復原前後的標記。整次都退完時標示已復原。回傳說明，不是面板做的就回傳 nil
      def undo_step(was, now, sec)
        run, n = was.split(':')
        return if n.nil? || was == now
        row = @history.find { |r| r[:step] && r[:step][0] == run }
        name = row ? row[:script] : '較早的面板修改'
        rest = now.start_with?("#{run}:") ? now.split(':')[1].to_i : 0
        text = rest.zero? ? "已復原「#{name}」，這次執行已全部退回" : "已復原「#{name}」的第 #{n} 步，還剩 #{rest} 步"
        undo_done(row || { :script => name, :time => '時間不明' }, 'ok', text, sec, rest.zero?)
        text
      end

      # 復原也留一筆紀錄，Claude 才知道模型已經退回
      def undo_done(row, status, text, sec, all = true)
        row[:undone] = true if status == 'ok' && all
        name = "復原_#{row[:script].sub(/\.rb\z/, '')}"
        record(name, "#{Time.now.strftime('%Y%m%d_%H%M%S_%L')}_#{name.gsub(%r{[/\\:\s]+}, '')}.rb", status, "#{row[:script]}（#{row[:time]}）\n#{text}", sec)
          .tap { @history.first[:desc] = all ? '把一次執行的修改全部退回' : '退回一次執行的其中一步' }
      end

      def model_info
        m = Sketchup.active_model
        return { :name => '（沒有開啟模型）', :dirty => false } unless m
        path = m.path.to_s
        { :name => path.empty? ? '（尚未存檔的新模型）' : File.basename(path), :dirty => m.respond_to?(:modified?) ? !!m.modified? : false }
      end

      private

      # 同一時間只跑一支
      def alone
        return result('error', '已有腳本在執行') if @busy
        @busy = true
        begin
          yield
        rescue SystemCallError => e
          result('error', "檔案處理失敗：#{e.message}")
        rescue StandardError => e
          result('error', "執行器內部錯誤：#{e.class} #{e.message}")
        ensure
          @busy = false unless @job
        end
      end

      # phase：'trial' 試算、'real' 正式執行、nil 一般腳本
      def perform(name, moved, params = {}, phase = nil, paced = false, after = nil)
        t0 = Time.now
        out = StringIO.new(String.new(:encoding => 'UTF-8'))
        box = Sandbox.new(out)
        job = { :name => name, :moved => moved, :phase => phase, :t0 => t0, :out => out, :box => box, :status => 'ok', :after => after, :path => model_path, :inside => inside? }
        Kit.begin_run(box, params)
        box.puts(phase == 'trial' ? '〔試算〕結束後全部取消，模型不會改' : '〔正式執行〕') if phase
        box.puts "參數：#{params.map { |k, v| "#{k}=#{v}" }.join('｜')}" unless params.empty?
        guard(job) { Kit.body { yield box } }
        if paced && more?(job)
          job[:size] = size
          @job = job
          return result('running', '')
        end
        step(job) while more?(job)
        close(job)
      end

      def more?(job)
        job[:status] == 'ok' && Kit.more?
      end

      def step(job)
        guard(job) { job[:phase] == 'trial' ? Kit.rehearse { Kit.step! } : Kit.step! }
      end

      # 段與段之間 ModraUp 可以操作，模型被動過就不再往下做
      def interrupted(job)
        pr = Kit.progress
        return "使用者按了停止（完成 #{pr[:done]}／#{pr[:total]} 段）" if job[:halt]
        return '執行途中換了模型' unless model_path == job[:path]
        return '執行途中進入了群組編輯' if inside? && !job[:inside]
        '執行途中模型被改過' unless size == job[:size]
      end

      def inside?
        m = Sketchup.active_model
        m && m.active_path && !m.active_path.empty? ? true : false
      end

      def size
        Sketchup.active_model && Kit.model_size
      end

      # 執行一段程式，把停止與錯誤寫進輸出和狀態
      def guard(job)
        box = job[:box]
        begin
          yield
        rescue SystemExit
          Kit.drop_steps
          box.puts '（腳本呼叫 exit，已結束腳本）'
        rescue Kit::Stop => e
          job[:status] = 'stopped'
          box.puts "停止，#{Kit.commits > 0 ? "前面完成的 #{Kit.commits} 步保留，這一步未改" : '模型未改'}：#{Kit.u(e.message)}"
        rescue ScriptError, StandardError, SystemStackError => e
          job[:status] = 'error'
          box.puts "執行錯誤：#{Kit.plain(e)}"
          box.puts((e.backtrace || []).select { |l| l.include?(File.basename(job[:moved])) }.first(5).join("\n"))
        end
      end

      def close(job)
        if job[:phase] == 'trial' && job[:status] == 'ok' && Kit.planned > Undo::LIMIT
          job[:box].puts "注意：正式執行估計約 #{Kit.planned} 步，超過 ModraUp 的復原上限 #{Undo::LIMIT} 步，做完不能整次復原。正式執行前請先按「備份」"
        end
        Kit.out = nil
        # 模型裡的名稱可能不是 UTF-8，先轉好再比對與寫紀錄
        text = job[:out].string.dup.force_encoding('UTF-8').scrub('?')
        status = job[:status]
        # 腳本自己攔下的錯誤會印「停止」或「未完成」，不能當成成功
        status = 'stopped' if status == 'ok' && text.lines.any? { |l| l =~ STOPPED }
        r = record(job[:name], job[:moved], status, text, Time.now - job[:t0], job[:phase])
        # 這次執行提交到第幾步，「復原這次執行」要用
        @history.first[:step] = [Kit.run_id, Kit.commits] if Kit.commits.to_i > 0 && job[:phase] != 'trial'
        job[:after] ? job[:after].call(r) : r
      end

      def missing
        result('error', '腳本已不在佇列，或內容剛被改過，請看更新後的清單')
      end

      def result(status, text)
        { :status => status, :text => text }
      end

      def move(path, dir)
        to = File.join(DIRS[dir], "#{Time.now.strftime('%Y%m%d_%H%M%S_%L')}_#{File.basename(path)}")
        File.rename(path, to)
        to
      end

      # 紀錄兩份：.log 給人看，.json 給 Claude Code 讀；先寫暫存檔再改名，避免讀到一半
      def record(name, moved, status, text, sec, phase = nil)
        now = Time.now.strftime('%Y-%m-%d %H:%M:%S')
        base = File.join(DIRS[:log], File.basename(moved, '.rb'))
        r = { :script => name, :status => status, :model => model_info[:name], :time => now, :seconds => sec.round(1), :output => text.chomp }
        r[:phase] = phase if phase
        atomic("#{base}.log", "腳本：#{name}\n模型：#{r[:model]}\n時間：#{now}\n\n#{r[:output]}\n\nRESULT: #{status}（#{r[:seconds]} 秒）\n")
        atomic("#{base}.json", JSON.pretty_generate(r))
        @history.unshift(r.merge(about_run(name, moved)))
        @history = @history.first(30)
        { :status => status, :text => r[:output], :log => "#{base}.log", :phase => phase }
      end

      def atomic(file, body)
        File.write("#{file}.tmp", body)
        File.rename("#{file}.tmp", file)
      end
    end
  end
end
