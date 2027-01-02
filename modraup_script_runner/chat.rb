# 對話：以雙向 JSON 連線呼叫本機的 Claude Code（與 VS Code 面板同一種方式）。不含介面。
# 同一段對話只開一個 Claude Code 行程，後續訊息直接送進去；設定改變或行程結束時才重開（以 --resume 接續）。
require 'json'
require 'fileutils'

module ScriptRunner
  class Chat
    RESULT_MAX = 6_000
    OUTPUT_MAX = 2_000
    KEEP = 300
    BLOCK = /^```ruby[ \t]*\r?\n(.*?)^```[ \t]*$/m
    # 整行只有〔腳本卡：drafts/檔名.rb〕
    DRAFT = %r{^[ \t]*[〔【]\s*腳本卡\s*[：:]\s*(?:(?:modraup/)?drafts/)?([^/\\〕】\r\n]+\.rb)\s*[〕】][ \t]*$}
    PHASE = { 'trial' => '｜試算，已全部取消，模型未改。成功時卡片上有「同意並正式執行」鍵；你只要說明結果，不要重貼卡片，也不要另外問要不要執行', 'real' => '｜正式執行。請使用者先在模型裡看過結果；他還沒說正常之前，不要出下一支依賴這次結果的腳本，也不要請他存檔' }.freeze
    LIMITS = %w[50,70 60,80 70,85 80,90].freeze
    NAME = /\A\s*#\s*檔名\s*[：:]\s*(.+?)\s*$/
    MODES = %w[default acceptEdits plan auto].freeze
    MODELS = ['', 'fable', 'opus', 'sonnet', 'haiku'].freeze
    EFFORTS = ['', 'low', 'medium', 'high', 'xhigh', 'max'].freeze
    # 這些工具每次內容差異大，不提供「這次對話都允許」
    ASK_EACH = %w[Bash AskUserQuestion ExitPlanMode].freeze

    attr_reader :messages, :activity, :live, :ask, :config, :files, :commands, :session
    # 回傳目前模型要用的修圖指示檔路徑（陣列，通用在前、專用在後）；由介面設定
    attr_accessor :guide
    # 回傳目前開著的模型是哪一案；由介面設定
    attr_accessor :model_case

    # 哪一案：檔名去掉版本與後面的字，例如 大樓_v1_2.skp 是「大樓」，同一案的各版本共用對話。還沒存檔時為空字串
    def self.case_name(file)
      name = Kit.u(File.basename(file.to_s, '.*'))
      name = (name.unicode_normalize rescue name)
      return '' if name.start_with?('（')
      short = name.sub(/[\s_.-]+v\d.*\z/i, '').sub(/_備份_\d.*\z/, '')
      short.empty? ? name : short
    end

    # finder：回傳 claude 執行檔路徑；測試時可換掉
    def initialize(dir, prompt_file, finder = nil)
      @dir = dir
      @prompt_file = prompt_file
      @finder = finder || method(:locate)
      @files = []
      @queue = []
      @commands = []
      FileUtils.mkdir_p([File.join(@dir, 'history'), File.join(@dir, 'attachments')])
      @config = { 'folder' => BASE, 'model' => '', 'effort' => '', 'mode' => 'default', 'chrome' => false, 'mcp' => false, 'limits' => '70,85' }.merge(read_json('config.json'))
      @config['folder'] = BASE unless File.directory?(@config['folder'].to_s)
      restore(read_json('state.json'))
    end

    # 正在回覆（行程可能在回覆之間仍開著）
    def running?
      @turn ? true : false
    end

    def alive?
      !@pid.nil?
    end

    def view
      { :messages => @messages, :running => running?, :activity => @activity, :live => @live, :ask => @ask && @ask[:view],
        :config => @config, :files => @files.map { |f| File.basename(f) }, :commands => @commands, :queued => @queue.size, :history => history, :context => @context, :halted => @halted && !running? ? true : false, :scroll => [@conv, @sent], :guide => guide_info, :case => case_info, :can_compact => !@session.nil? && !running?, :can_side => !@session.nil?,
        :since => @turn && @since ? (@since.to_f * 1000).round : nil }
    end

    def configure(key, value)
      ok = case key
           when 'mode' then MODES.include?(value)
           when 'model' then MODELS.include?(value)
           when 'effort' then EFFORTS.include?(value)
           when 'limits' then LIMITS.include?(value)
           when 'chrome', 'mcp' then [true, false].include?(value)
           when 'folder' then !running? && File.directory?(value.to_s)
           end
      return unless ok && @config[key] != value
      # 對話紀錄跟著工作資料夾，換資料夾就開新對話
      reset if key == 'folder'
      @config[key] = value
      write_json('config.json', @config)
    end

    # ---- 對話紀錄 ----

    def reset
      return if running?
      shutdown
      archive
      restore({})
      save
    end

    # ---- 哪一案 ----

    def now_case
      @model_case ? @model_case.call.to_s : ''
    end

    # :own 這段對話是哪一案，:now 目前模型是哪一案，:tip 要不要提示（other 不同案、unknown 沒有記錄），:old 目前這案最近的舊對話
    def case_info
      own = @case.to_s
      now = now_case
      tip = own.empty? ? 'unknown' : 'other' unless now.empty? || own == now || @messages.empty? || @stay.include?(now)
      { :own => own, :now => now, :tip => tip, :old => tip && history.find { |h| h[:case] == now } }
    end

    # 使用者回答提示。bind：沒有記錄的舊對話記為目前這案；stay：留在這段對話，換對話前不再提示
    def bind_case
      return unless @case.to_s.empty? && !now_case.empty?
      @case = now_case
      save
    end

    def stay
      @stay |= [now_case]
    end

    # 這張卡片是給哪一案的；不知道時為空字串
    def case_of(id)
      m = @messages.find { |x| x['script'] && x['script']['id'] == id }
      return (m['script']['case'] || @case).to_s if m
      history
      @filed[id].to_s
    end

    def history
      @filed = {} unless @history
      @history ||= Dir[File.join(@dir, 'history', '*.json')].sort.reverse.first(40).map do |f|
        d = JSON.parse(File.read(f, :encoding => 'UTF-8')) rescue next
        id = File.basename(f, '.json')
        # 舊對話裡還沒執行的卡片仍在待執行清單，記下是哪一案
        (d['messages'] || []).each { |m| (s = m['script']) && s['status'] == 'waiting' && @filed[s['id']] = s['case'] || d['case'] }
        { :id => id, :case => d['case'].to_s, :title => title(d['messages'] || []), :time => id.sub(/\A(\d{4})(\d\d)(\d\d)_(\d\d)(\d\d).*/, '\1-\2-\3 \4:\5'), :folder => File.basename(d['folder'].to_s) }
      end.compact
    end

    # 第一則有內容的訊息當標題（太短的跳過），只有附件就用檔名
    def title(messages)
      mine = messages.select { |m| m['role'] == 'user' }
      texts = mine.map { |m| m['text'].to_s.strip.gsub(/\s+/, ' ') }.reject(&:empty?)
      files = mine.flat_map { |m| m['files'] || [] }
      (texts.find { |t| t.size >= 4 } || texts.first || (files.any? ? "附件：#{files.first}" : '（沒有標題）'))[0, 60]
    end

    def open_history(id)
      path = File.join(@dir, 'history', "#{File.basename(id.to_s)}.json")
      return if running? || !File.file?(path)
      data = JSON.parse(File.read(path, :encoding => 'UTF-8'))
      shutdown
      archive
      File.delete(path)
      restore(data)
      @config['folder'] = data['folder'] if File.directory?(data['folder'].to_s)
      write_json('config.json', @config)
      save
    end

    # ---- 附件 ----

    def attach(path)
      @files << path if path && File.file?(path) && !@files.include?(path)
    end

    def attach_data(name, base64)
      path = attachment_path(name)
      File.binwrite(path, base64.to_s.unpack1('m'))
      attach(path)
    end

    def attachment_path(name)
      safe = File.basename(name.to_s.gsub(%r{[/\\:*?"<>|\x00-\x1f]}, '_')).gsub(/\A\.+/, '')
      File.join(@dir, 'attachments', "#{Time.now.strftime('%m%d_%H%M%S_%L')}_#{safe.empty? ? '附件' : safe}")
    end

    def detach(index)
      @files.delete_at(index) if index.between?(0, @files.size - 1)
    end

    # ---- 送出 ----

    # 使用者送出訊息；context 為模型與選取狀態。回覆中送出的會排隊
    def send_text(text, context)
      text = text.to_s.strip
      return if text.empty? && @files.empty?
      return reset if text == '/clear'
      @case = now_case if @messages.empty? && !now_case.empty?
      files = @files
      @files = []
      @readable |= files
      @sent += 1
      push('user', text, files.empty? ? {} : { 'files' => files.map { |f| File.basename(f) } })
      # 斜線指令必須在最前面，所以不附模型狀態
      return deliver(text) if text.start_with?('/') && files.empty?
      list = files.empty? ? '' : "〔使用者附加的檔案，請用 Read 讀取〕\n#{files.map { |f| "- #{f}" }.join("\n")}\n\n"
      deliver("〔ModraUp 狀態〕\n#{context}\n〔狀態結束〕\n\n#{list}#{text}")
    end

    # 面板與狀態列顯示用：{ :name, :time }，沒有指示時為 nil
    def guide_info
      fs = @guide ? @guide.call : []
      fs.empty? ? nil : { :name => fs.map { |f| Kit.u(File.basename(f, '.md')).sub(/\A[^_]*_/, '') }.join('＋'), :time => fs.map { |f| File.mtime(f) }.max.strftime('%m-%d %H:%M') }
    rescue SystemCallError
      nil
    end

    # 釘選或取消；釘選的訊息不會因為對話太長被移掉
    def pin(mid)
      m = find_message(mid) or return
      m['pin'] ? m.delete('pin') : m['pin'] = true
      save
    end

    def find_message(mid)
      @messages.find { |m| m['mid'] == mid }
    end

    def mine?(id)
      @messages.any? { |m| m['script'] && m['script']['id'] == id }
    end

    # 記下這次用的參數，卡片會顯示上次的值
    def remember(id, values)
      msg = @messages.reverse.find { |m| m['script'] && m['script']['id'] == id }
      return unless msg && values.is_a?(Hash)
      msg['script']['values'] = values
      save
    end

    # drafts 的檔案改過後，還沒執行的卡片換成新內容並移到最下方。由計時器呼叫
    def sync_drafts
      @messages.dup.each do |m|
        s = m['script']
        next unless s && s['draft'] && s['status'] == 'waiting' && Core.find(s['id'])
        src = Core.draft(s['draft'])
        next if src.nil? || src == s['src']
        Core.withdraw(s['id'])
        s.merge!(card(Core.enqueue(s['draft'], src), src)).merge!('updated' => true)
        lower(m)
        save
      end
    rescue SystemCallError
      nil # 檔案正在寫入，下次再看
    end

    # 執行過或略過的腳本卡再放進佇列一次；drafts 有新版就用新版。回傳新的佇列項目，:changed 表示內容和卡片上看到的不同
    def rerun(id)
      msg = @messages.reverse.find { |m| m['script'] && m['script']['id'] == id }
      return unless msg && msg['script']['src']
      s = msg['script']
      src = (s['draft'] && Core.draft(s['draft'])) || s['src']
      changed = src != s['src']
      s.merge!(card(item = Core.enqueue(s['draft'] || s['name'], src), src)).merge!('updated' => changed)
      @sent += 1 if lower(msg)
      save
      item.merge(:changed => changed)
    end

    # 更新過的卡片移到對話最下方，原位置留一行說明；已經在最下方就不動
    def lower(msg)
      return if @messages.last.equal?(msg)
      s = msg.delete('script')
      # 移動過的卡片原位置已經有說明，不再多留一行
      msg['again'] ? @messages.reject! { |m| m.equal?(msg) } : msg['moved'] = s['name']
      push('assistant', '', 'script' => s, 'again' => true)
      true
    end
    private :lower

    # 使用者同意正式執行後，卡片改指到放行的那一份
    def approve(id)
      msg = @messages.reverse.find { |m| m['script'] && m['script']['id'] == id }
      return Core.approve(id) unless msg
      s = msg['script']
      raise Kit::Stop, 'drafts 的內容在試算後改過，請重新試算' if s['draft'] && Core.draft(s['draft']) != s['src']
      item, values = Core.approve(id)
      s.merge!(card(item, s['src'])).merge!('values' => values, 'updated' => false, 'phase' => nil)
      save
      [item, values]
    end

    # 存檔結果寫進對話，讓使用者和 Claude 都看得到
    def note(text)
      push('note', text)
    end

    # 腳本執行完，把結果送回給 Claude。phase：'trial' 試算、'real' 正式執行
    def script_done(id, status, output, context, log = nil, phase = nil)
      msg = @messages.reverse.find { |m| m['script'] && m['script']['id'] == id }
      return unless msg
      msg['script'].merge!('status' => status, 'phase' => phase)
      return save if status == 'skipped'
      out = output.to_s
      if out.size > RESULT_MAX
        cut = out[0, RESULT_MAX]
        cut = cut[0, cut.rindex("\n")] if cut.rindex("\n").to_i > RESULT_MAX / 2
        out = "#{cut}\n…（內容不完整：只傳前 #{cut.lines.size} 行，全部 #{out.lines.size} 行、#{out.size} 字#{log ? "；完整內容在 #{log}，需要時用 Grep 或分段 Read" : ''}）"
      end
      push('result', out, 'name' => msg['script']['name'], 'status' => status, 'phase' => phase)
      deliver("〔腳本執行結果〕#{msg['script']['name']}｜狀態：#{status}#{PHASE[phase]}\n#{out}\n〔結果結束〕\n\n〔ModraUp 狀態〕\n#{context}\n〔狀態結束〕\n\n請根據結果繼續。")
    end

    # 回答權限詢問。answer：allow / always / deny；選擇題時附 answers，計畫被退時附 note
    def answer(id, choice, answers = nil, note = nil)
      return unless @ask && @ask[:id] == id
      a = @ask
      @ask = @asks.shift
      keep_answer(a, choice, answers, note)
      if choice == 'deny'
        return reply_to(a[:id], 'behavior' => 'deny', 'message' => note.to_s.empty? ? '使用者不同意這個動作。' : "使用者不同意，並說：#{note}")
      end
      @allowed << a[:key] if choice == 'always' && !ASK_EACH.include?(a[:tool])
      input = answers.is_a?(Hash) ? a[:input].merge('answers' => answers) : a[:input]
      reply_to(a[:id], 'behavior' => 'allow', 'updatedInput' => input)
    end

    # 把題目和使用者的回覆留在對話裡；一般的「允許」不記，免得洗版
    def keep_answer(a, choice, answers, note)
      qs = a[:view][:questions]
      if qs
        rows = qs.map { |q| [q['question'].to_s, choice == 'deny' ? '（不回答）' : (answers.is_a?(Hash) ? answers[q['question']] : nil).to_s] }
      elsif a[:tool] == 'ExitPlanMode' || !note.to_s.empty?
        rows = [[a[:tool] == 'ExitPlanMode' ? '要照這個計畫做嗎？' : "要允許「#{a[:view][:label]}」嗎？", (choice == 'deny' ? '不同意' : '同意') + (note.to_s.empty? ? '' : "：#{note}")]]
      end
      return unless rows
      @sent += 1
      push('answer', rows.map { |q, x| "#{q}\n#{x}" }.join("\n\n"), 'qa' => rows)
    end
    private :keep_answer

    # 把前面的對話整理成摘要，接著同一段對話繼續
    def compact
      deliver('/compact') unless running? || @session.nil?
    end

    # 停止這次回覆；排隊的訊息保留，等使用者按「繼續」或再送訊息時才送出
    def stop
      return unless running?
      @stopped ||= Time.now
      signal('INT')
    end

    # 停止後繼續：先送排隊的訊息，沒有排隊就請 Claude 接著做
    def resume
      return if running? || !@halted
      @sent += 1
      return start(*@queue.shift) unless @queue.empty?
      push('user', '繼續')
      start('請繼續剛才被停止的工作。')
    end

    # 結束閒置中的行程（新對話、換資料夾、開舊對話時）
    def shutdown
      return unless alive?
      @in.close if @in && !@in.closed?
      @in = nil
      signal('TERM')
      Process.detach(@pid)
      @pid = nil
    end

    # 由計時器呼叫：讀新輸出、檢查行程是否結束。有新內容時回傳 true
    def poll
      return false unless alive?
      flush
      got = drain
      done, st = reap
      unless done
        signal('KILL') if @stopped && Time.now - @stopped > 4
        return got
      end
      drain
      exited(st)
      true
    end

    private

    def locate
      # 從圖示開啟的程式沒有終端機的 PATH，所以經由登入殼層找一次
      path = IO.popen(['/bin/zsh', '-lc', 'command -v claude'], :err => File::NULL, &:read).to_s.lines.map(&:strip).select { |l| l.start_with?('/') }.last
      path || [File.expand_path('~/.local/bin/claude'), '/opt/homebrew/bin/claude', '/usr/local/bin/claude'].find { |f| File.executable?(f) }
    end

    def command
      sys = File.join(@dir, 'system_prompt.md')
      rules = File.join(BASE, 'CLAUDE.md')
      other = File.expand_path(@config['folder']) != File.expand_path(BASE)
      body = Asset.read(@prompt_file)
      # 說明裡的 modraup/、drafts/ 都是指這裡；工作資料夾不同時，相對路徑會寫錯地方
      body += "\n\n# 檔案位置\n上文的 modraup/、drafts/、MD/、data/、log/ 都在「#{BASE}」。工作資料夾是另一個（#{@config['folder']}），讀寫這些檔案一律用完整路徑，例如 #{File.join(DRAFTS, 'xxx.rb')}；腳本卡那一行仍寫〔腳本卡：drafts/xxx.rb〕。" if other
      # 工作資料夾就是 modraup 時，Claude Code 會自己讀 CLAUDE.md
      body += "\n\n# 使用者的模型說明（modraup/CLAUDE.md）\n#{File.read(rules, :encoding => 'UTF-8')}" if other && File.file?(rules)
      rule = guide_text
      body += "\n\n# 修圖指示（由使用者訂定；寫腳本前逐項遵守，和上面的一般說明不同時以這裡為準。通用與模型專用不同時，以專用的為準）\n#{rule}" if rule
      File.write(sys, body)
      @sys = body
      cmd = [@claude, '-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--include-partial-messages',
             '--permission-prompt-tool', 'stdio', '--permission-mode', @config['mode'], '--append-system-prompt-file', sys, '--allowedTools', 'WebSearch',
             # 預設會把系統提示記在對話開頭、接續時照用舊的；關掉後，舊對話也會用到新的指示
             '--system-prompt-snapshot', 'off']
      cmd += ['--add-dir', BASE] if other
      cmd += ['--model', @config['model']] unless @config['model'].empty?
      cmd += ['--effort', @config['effort']] unless @config['effort'].empty?
      cmd << '--chrome' if @config['chrome']
      # 預設不載入 MCP（啟動快、每則訊息少帶工具清單）；需要時在「＋」裡開啟
      cmd += ['--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}'] unless @config['mcp']
      cmd
    end

    def guide_text
      fs = @guide ? @guide.call : []
      fs.empty? ? nil : fs.map { |f| File.read(f, :mode => 'r:BOM|UTF-8') }.join("\n\n")
    rescue SystemCallError
      nil
    end

    def deliver(prompt)
      @queue << [prompt, now_case]
      start(*@queue.shift) unless running?
      nil
    end

    # at：送出時開著的是哪一案，這次回覆的腳本卡都記為這一案
    def start(prompt, at = now_case)
      @at = at
      @claude ||= @finder.call
      return push('error', '找不到 Claude Code。請先在終端機安裝並登入，再重開 ModraUp。') unless @claude
      if alive?
        done, st = reap
        exited(st) if done
      end
      cmd = command
      # 設定或指示改了就重開，新行程以 --resume 接續同一段對話
      shutdown if alive? && (cmd != @cmd || @sys != @loaded)
      spawn(cmd) unless alive?
      @turn = true
      @since = Time.now
      @reply = nil
      @stopped = nil
      @halted = false
      @live = nil
      @asks = []
      @compacting = prompt.start_with?('/compact')
      @activity = @compacting ? '壓縮上下文中' : '思考中'
      write('type' => 'user', 'message' => { 'role' => 'user', 'content' => prompt })
      nil
    rescue SystemCallError => e
      @pid = nil
      @turn = false
      push('error', "無法啟動 Claude Code：#{e.message}")
    end

    def spawn(cmd)
      @out, @err = %w[out.jsonl err.txt].map { |n| File.join(@dir, n) }
      # 清掉 API 金鑰，固定使用訂閱登入
      env = { 'ANTHROPIC_API_KEY' => nil, 'PATH' => "#{File.dirname(@claude)}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" }
      input, @in = IO.pipe
      @buffer = String.new
      full = @session ? cmd + ['--resume', @session] : cmd
      @pid = Process.spawn(env, *full, :in => input, :out => [@out, 'w'], :err => [@err, 'w'], :chdir => @config['folder'], :pgroup => true)
      input.close
      @cmd = cmd
      @loaded = @sys
      @offset = 0
      @tail = String.new
    end

    # 行程結束了沒；回傳 [是否結束, 結束狀態]
    def reap
      done, st = Process.waitpid2(@pid, Process::WNOHANG)
      [done, st]
    rescue Errno::ECHILD
      [@pid, nil]
    end

    def reply_to(id, response)
      write('type' => 'control_response', 'response' => { 'subtype' => 'success', 'request_id' => id, 'response' => response })
    end

    # 寫入不可卡住 ModraUp，寫不完的留到下次
    def write(obj)
      @buffer << JSON.generate(obj).b << "\n"
      flush
    end

    def flush
      return if @in.nil? || @buffer.empty?
      n = @in.write_nonblock(@buffer)
      @buffer = @buffer.byteslice(n..-1)
    rescue IO::WaitWritable
      nil
    rescue Errno::EPIPE
      @buffer.clear
    end

    def signal(name)
      Process.kill(name, -@pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def drain
      data = File.open(@out, 'rb') { |f| f.seek(@offset); f.read }
      return false if data.nil? || data.empty?
      @offset += data.bytesize
      @tail << data
      # 只處理完整的行，避免中文字或 JSON 被切一半
      while (i = @tail.index("\n"))
        line = @tail.slice!(0..i).force_encoding('UTF-8').scrub
        d = JSON.parse(line) rescue next
        event(d) if d.is_a?(Hash)
      end
      true
    end

    def event(d)
      sub = d['parent_tool_use_id'] # 子代理人的內容不顯示全文
      case d['type']
      when 'system' then system_event(d)
      when 'stream_event'
        delta = d.dig('event', 'delta')
        (@live ||= String.new) << delta['text'].to_s if !sub && delta.is_a?(Hash) && delta['type'] == 'text_delta'
      when 'assistant'
        measure(d['message']) unless sub
        blocks(d).each { |b| assistant(b, sub) }
      when 'user' then blocks(d).each { |b| tool_result(b) if b['type'] == 'tool_result' }
      when 'control_request' then permission(d['request_id'], d['request'] || {})
      when 'control_cancel_request'
        @asks.reject! { |a| a[:id] == d['request_id'] }
        @ask = @asks.shift if @ask && @ask[:id] == d['request_id']
      when 'result'
        @reply = d
        capacity(d['modelUsage'])
        finish(nil) if @turn
      end
    end

    def system_event(d)
      case d['subtype']
      when 'init' then begin_session(d)
      when 'status' then @activity = '壓縮上下文中' if @turn && d['status'] == 'compacting'
      when 'compact_boundary'
        # 摘要後的用量不含系統提示，等下一則回覆才有準確數字
        @compacting = false
        @activity = '思考中' if @turn
        was = @context['used']
        @context = @context.merge('used' => nil, 'compacted' => true)
        push('note', "已壓縮上下文#{was ? "（壓縮前約 #{(was / 1000.0).round} 千 token）" : ''}，用量在下次回覆後更新。")
      end
    end

    # 目前用量＝最後一則主對話回覆的輸入量；result 裡的 token 數是累計值，不能用
    def measure(message)
      u = message.is_a?(Hash) ? message['usage'] : nil
      return unless u.is_a?(Hash)
      n = %w[input_tokens cache_creation_input_tokens cache_read_input_tokens].map { |k| u[k].to_i }.inject(:+)
      return unless n > 0
      @model = message['model']
      @context = { 'used' => n, 'window' => @context['window'] }
    end

    def capacity(usage)
      return unless usage.is_a?(Hash)
      hit = usage[@model] || usage.find { |k, _| @model && k.start_with?(@model) }.to_a[1]
      n = hit.is_a?(Hash) ? hit['contextWindow'].to_i : 0
      @context = @context.merge('window' => n) if n > 0
    end

    def begin_session(d)
      @session = d['session_id'] || @session
      @commands = Array(d['slash_commands']) - Array(d['terminal_slash_commands'])
      save
    end

    def blocks(d)
      c = d.dig('message', 'content')
      c.is_a?(Array) ? c.select { |b| b.is_a?(Hash) } : []
    end

    def assistant(b, sub)
      case b['type']
      when 'text'
        return if sub
        @live = nil
        accept(b['text'].to_s) unless b['text'].to_s.strip.empty?
      when 'tool_use'
        @activity = "#{tool_label(b['name'])}中"
        push('tool', brief(b['input']), 'name' => tool_label(b['name']), 'id' => b['id'], 'status' => 'run') unless b['name'] == 'AskUserQuestion'
      end
    end

    def tool_result(b)
      @activity = '思考中'
      msg = @messages.reverse.find { |m| m['role'] == 'tool' && m['id'] == b['tool_use_id'] }
      return unless msg
      c = b['content']
      text = c.is_a?(Array) ? c.map { |x| x['text'] || "〔#{x['type']}〕" }.join("\n") : c.to_s
      msg['output'] = text.size > OUTPUT_MAX ? "#{text[0, OUTPUT_MAX]}\n…" : text
      msg['status'] = b['is_error'] ? 'error' : 'ok'
      save
    end

    TOOLS = { 'Read' => '讀取', 'Write' => '寫入檔案', 'Edit' => '修改檔案', 'NotebookEdit' => '修改檔案', 'Bash' => '執行指令', 'WebSearch' => '搜尋網路',
              'WebFetch' => '讀取網頁', 'Glob' => '找檔案', 'Grep' => '搜尋內容', 'Task' => '子代理人', 'Agent' => '子代理人', 'Skill' => '技能', 'TodoWrite' => '更新待辦',
              'ExitPlanMode' => '提出計畫', 'AskUserQuestion' => '詢問' }.freeze

    def tool_label(name)
      TOOLS[name] || name.to_s.sub(/\Amcp__/, '').sub('__', '：')
    end

    def brief(input)
      i = input.is_a?(Hash) ? input : {}
      (i['command'] || i['file_path'] || i['url'] || i['query'] || i['pattern'] || i['description'] || i['skill'] || i.reject { |k, _| k == 'plan' }.to_json).to_s[0, 300]
    end

    def permission(id, req)
      return reply_to(id, {}) unless req['subtype'] == 'can_use_tool'
      tool = req['tool_name'].to_s
      input = req['input'] || {}
      # 使用者自己附加的檔案、這次對話已允許的工具，不再詢問
      # 「都允許」對 drafts 的腳本檔只放行 drafts，不放行其他位置的寫檔
      key = %w[Write Edit].include?(tool) && Core.draft_path?(input['file_path']) ? 'drafts' : tool
      if @allowed.include?(tool) || @allowed.include?(key) || (tool == 'Read' && @readable.include?(input['file_path']))
        return reply_to(id, 'behavior' => 'allow', 'updatedInput' => input)
      end
      item = { :id => id, :tool => tool, :key => key, :input => input,
               :view => { :id => id, :tool => tool, :label => tool_label(tool), :detail => detail(tool, input), :note => input['description'].to_s,
                          :questions => tool == 'AskUserQuestion' ? input['questions'] : nil, :always => !ASK_EACH.include?(tool), :scope => key == 'drafts' ? '（只限 drafts 的腳本檔）' : '' } }
      @ask ? @asks << item : @ask = item
    end

    def detail(tool, i)
      case tool
      when 'Bash' then i['command'].to_s
      when 'Write' then "#{i['file_path']}\n\n#{i['content'].to_s[0, 4000]}"
      when 'Edit' then "#{i['file_path']}\n\n#{i['old_string'].to_s.gsub(/^/, '- ')}\n#{i['new_string'].to_s.gsub(/^/, '+ ')}"
      when 'WebFetch' then i['url'].to_s
      when 'ExitPlanMode' then i['plan'].to_s
      else JSON.pretty_generate(i)[0, 4000]
      end
    end

    # 行程自己結束（停止、出錯、被關掉）
    def exited(status)
      @pid = nil
      @in.close if @in && !@in.closed?
      @in = nil
      finish(status) if @turn
    end

    # 一次回覆結束；行程若還開著就留給下一則訊息
    def finish(status)
      @turn = false
      @since = nil
      @activity = @live = @ask = nil
      @asks = []
      @messages.each { |m| m['status'] = 'stopped' if m['role'] == 'tool' && m['status'] == 'run' }
      r = @reply
      if @stopped then push('error', '已停止這次回覆。')
      elsif r.nil? || r['is_error'] || r['subtype'].to_s.start_with?('error')
        text = r ? (r['result'] || Array(r['errors']).join("\n")).to_s : (File.read(@err, :encoding => 'UTF-8').scrub.strip rescue '')
        text = 'Claude Code 沒有回覆' if text.empty?
        # 登入等錯誤會先以回覆形式出現一次，不重複顯示
        @messages.pop if @messages.last && @messages.last['role'] == 'assistant' && @messages.last['text'] == text
        code = status && status.exitstatus
        push('error', "#{text[0, 800]}#{code ? "（代碼 #{code}）" : ''}\n登入問題請在終端機執行 claude 登入；舊對話失效請按「新對話」。")
      end
      push('note', "沒有壓縮：#{(r && r['result']).to_s.empty? ? '目前內容可能太少' : r['result'].to_s[0, 300]}") if @compacting && !@stopped && r && !r['is_error']
      @compacting = false
      save
      @halted = @stopped ? true : false
      start(*@queue.shift) unless @queue.empty? || @halted
    end

    # 找出第一支有「# 檔名：」的腳本，放進佇列；其他程式碼區塊只顯示
    def accept(text)
      src = text.scan(BLOCK).map(&:first).find { |s| s =~ NAME }
      return accept_draft(text) unless src
      body = text.sub(/^```ruby[ \t]*\r?\n#{Regexp.escape(src)}^```[ \t]*$/, '').strip
      push('assistant', body, 'script' => tagged(card(Core.enqueue(src[NAME, 1], src), src)))
    end

    # 回覆只寫〔腳本卡：drafts/檔名.rb〕時，內容由檔案讀入
    def accept_draft(text)
      name = text[DRAFT, 1]
      return push('assistant', text) unless name
      name = name.strip
      src = Core.draft(name)
      body = text.sub(DRAFT, '').strip
      unless src
        push('assistant', body)
        return push('error', "讀不到 drafts/#{name}，沒有產生腳本卡。請讓 Claude 確認檔案已寫入 modraup/drafts（UTF-8、500 KB 以內）。")
      end
      # 同一個檔案的舊卡還沒執行就收回，避免按到舊版
      @messages.dup.each do |m|
        s = m['script']
        next unless s && s['draft'] == name && s['status'] == 'waiting'
        Core.withdraw(s['id'])
        s['status'] = 'replaced'
        @messages.reject! { |x| x.equal?(m) } if m['again']
      end
      push('assistant', body, 'script' => tagged(card(Core.enqueue(name, src), src).merge('draft' => name)))
    end

    def tagged(s)
      @at.to_s.empty? ? s : s.merge('case' => @at)
    end

    def card(item, src)
      { 'id' => item[:id], 'name' => item[:name], 'mode' => item[:mode], 'src' => src, 'status' => 'waiting',
        'target' => item[:target], 'root' => item[:root], 'params' => item[:params], 'trial' => item[:trial], 'paced' => item[:paced], 'risky' => item[:risky], 'pc' => item[:pc] }
    end

    def push(role, text, extra = {})
      @messages << { 'role' => role, 'text' => text, 'mid' => @mid += 1, 'time' => Time.now.to_i }.merge(extra)
      # 太長時移掉最舊的，釘選的留著
      while @messages.size > KEEP && (i = @messages[0..-2].index { |m| !m['pin'] })
        @messages.delete_at(i)
      end
      save
      nil
    end

    # ---- 存檔 ----

    def restore(d)
      # 面板用這兩個數字判斷要不要捲到底；訊息滿 300 則後不能只看則數
      @conv = @conv.to_i + 1
      @sent = 0
      @queue = []
      @halted = false
      @session = d['session']
      @case = d['case']
      @stay = []
      @messages = d['messages'] || []
      # 舊對話的訊息沒有編號，補上；時間沒有記過，不補
      @mid = @messages.map { |m| m['mid'].to_i }.max.to_i
      @messages.each { |m| m['mid'] ||= @mid += 1 }
      @allowed = []
      @readable = d['readable'] || []
      @context = d['context'].is_a?(Hash) ? d['context'] : {}
    end

    def snapshot
      { 'session' => @session, 'case' => @case, 'folder' => @config['folder'], 'readable' => @readable, 'context' => @context, 'messages' => @messages }
    end

    def save
      write_json('state.json', snapshot)
    end

    def archive
      @history = nil
      return if @messages.empty?
      # 同一毫秒已有封存就換下一個名稱，不蓋掉別段對話
      t = Time.now
      t += 0.001 while File.exist?(File.join(@dir, name = "history/#{t.strftime('%Y%m%d_%H%M%S_%L')}.json"))
      write_json(name, snapshot)
    end

    def write_json(name, data)
      path = File.join(@dir, name)
      File.write("#{path}.tmp", JSON.generate(data))
      File.rename("#{path}.tmp", path)
    end

    def read_json(name)
      path = File.join(@dir, name)
      d = File.file?(path) ? JSON.parse(File.read(path, :encoding => 'UTF-8')) : {}
      d.is_a?(Hash) ? d : {}
    rescue JSON::ParserError
      {}
    end
  end

  # 旁聊：接著主對話目前的內容另開一份副本來問，不寫進主對話，也不能改檔案或產生腳本卡
  class SideChat < Chat
    HINT = '〔這是旁聊：只回答問題，不要寫腳本、不要改檔案、不要執行指令。這裡的內容不會進入主對話。〕'

    # main：主對話；about：使用者按的那則訊息
    def open_from(main, about)
      return if running? || main.session.nil?
      shutdown
      restore('session' => main.session)
      @config = main.config.merge('mode' => 'default')
      @guide = main.guide
      @about = about
      @open = true
    end

    def close
      stop if running?
      shutdown
      @turn = false
      @open = false
    end

    def open?
      @open ? true : false
    end

    def ask_side(text)
      text = text.to_s.strip
      return if text.empty? || running? || !@open
      push('user', text)
      quote = @about && @messages.size == 1 ? "使用者問的是這則訊息：\n「#{@about['text'].to_s[0, 1500]}」\n\n" : ''
      deliver("#{HINT}\n\n#{quote}#{text}")
    end

    def view
      { :messages => @messages, :running => running?, :activity => @activity, :live => @live, :about => @about ? @about['text'].to_s.strip[0, 80] : '' } if @open
    end

    private

    def command
      super + ['--fork-session']
    end

    # 不必問使用者：唯讀工具由 Claude Code 自己放行，其他一律不同意
    def permission(id, req)
      reply_to(id, req['subtype'] == 'can_use_tool' ? { 'behavior' => 'deny', 'message' => '旁聊只回答問題，不能使用這個工具。' } : {})
    end

    def accept(text)
      push('assistant', text)
    end

    # 旁聊不留紀錄
    def save; end

    def archive; end
  end
end
