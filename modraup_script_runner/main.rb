# 介面：面板、選單、更新計時器。計時器只更新清單與讀取 Claude 的回覆，絕不執行腳本。
require File.join(File.dirname(File.expand_path(__FILE__)), 'core.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'update.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'chat.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'output.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'tools.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'watch.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'flow.rb')
require File.join(File.dirname(File.expand_path(__FILE__)), 'hub.rb')

module ScriptRunner
  class << self
    def boot
      Core.setup
      @chat = Chat.new(File.join(BASE, 'chat'), File.join(ROOT, 'prompt.md'))
      @chat.guide = lambda { guide_files }
      @chat.model_case = lambda { Chat.case_name(Core.model_path) }
      @side = SideChat.new(File.join(BASE, 'chat', 'side'), File.join(ROOT, 'prompt.md'))
      @flow = Flow.new(File.join(BASE, 'MD'), saved('flow')) { |n| keep('flow', n) }
      @layout = saved('layout')
      @out = Output.new
      @watch = Watch.new
      @update = Update.new
      @window = defined?(Sketchup) && Sketchup.respond_to?(:read_default) ? Sketchup.read_default('modraup_claude.script_runner', 'window', false) == true : false
      @log_on = defined?(Sketchup) && Sketchup.respond_to?(:read_default) ? Sketchup.read_default('modraup_claude.script_runner', 'log_on', false) == true : false
      Core.live_hook = lambda { |t| @out.add('script', t); push_log }
      Tee.install(lambda { |k, t| @out.add(k, t); push_log })
      @known = Core.waiting.map { |x| x[:id] }
      add_menu
      Hub.toolbar
      start_refresh
      puts "Claude 面板 v#{VERSION} 已載入。開啟：ScriptRunner.show"
    end

    def show
      return fallback unless html?
      if @dialog && @dialog.visible?
        @dialog.bring_to_front
      else
        @dialog = build
        @dialog.show
      end
      begin
        @update.auto
      rescue StandardError => e
        puts "Claude 面板：沒有檢查新版（#{e.message}）"
      end
      refresh
      nil
    end

    PC_WARN = '這支腳本可能會動到電腦（檔案、程式或網路），試算也不會還原。不是你要求的就不要執行。'

    # 沒有面板時的備用方式：跳視窗確認後執行第一支
    def run_next
      it = Core.waiting.first
      return puts('Claude 面板：沒有待執行的腳本') unless it
      return puts('Claude 面板：此版 ModraUp 沒有確認視窗，基於安全不執行') unless ui?(:messagebox)
      kind = it[:mode] == 'modify' ? '會修改模型' : '未偵測到修改指令'
      kind += "\n注意：#{PC_WARN}" if it[:pc]
      from = other_case(@chat.case_of(it[:id]))
      kind += "\n注意：這支是「#{from}」的對話寫的，目前開的是「#{@chat.now_case}」" if from
      dirty = Core.model_info[:dirty] ? "\n注意：模型有未存檔的變更" : ''
      ans = UI.messagebox("要執行這支腳本嗎？\n\n#{it[:name]}\n#{kind}#{dirty}\n\n#{it[:note]}", defined?(MB_YESNO) ? MB_YESNO : 4)
      return puts('Claude 面板：未執行，檔案留在 queue') unless ans == (defined?(IDYES) ? IDYES : 6)
      report(Core.run(it[:id]))
    end

    def status
      puts status_text
    end

    def status_text
      "Claude 面板 v#{VERSION}｜待執行 #{Core.waiting.size} 支｜清單更新：#{@timer ? '開' : '關'}｜面板：#{html? ? '支援' : '不支援'}｜#{BASE}"
    end

    def open_folder
      UI.openURL("file://#{BASE.gsub(' ', '%20')}") if ui?(:openURL)
    end

    def check
      puts check_text
    end

    # 環境檢查：列出此版 ModraUp 支援的功能，以及能不能從這裡呼叫 Claude Code。只查詢，不改任何東西
    def check_text
      m = Sketchup.active_model
      rows = [['外掛版本', VERSION], ['Ruby', "#{RUBY_VERSION} #{RUBY_PLATFORM}"], ['面板 HtmlDialog', html?], ['計時器', ui?(:start_timer) && ui?(:stop_timer)],
              ['確認視窗', ui?(:messagebox)], ['選單', ui?(:menu)], ['選檔視窗', ui?(:openpanel)], ['選資料夾視窗', ui?(:select_directory)], ['模型截圖', m ? m.active_view.respond_to?(:write_image) : '沒有開啟模型'], ['偵測未存檔', m ? m.respond_to?(:modified?) : '沒有開啟模型'], ['外部程式 spawn', Process.respond_to?(:spawn)]]
      begin
        # 經由登入殼層找，因為從圖示開啟的程式沒有終端機的 PATH
        out = IO.popen(['/bin/zsh', '-lc', 'command -v claude && claude --version'], :err => [:child, :out], &:read).to_s.strip
        rows << ['Claude Code', out.empty? ? '找不到' : out.lines.map(&:strip).last(2).join('｜')]
      rescue StandardError, NotImplementedError => e
        rows << ['Claude Code', "無法呼叫（#{e.class}）"]
      end
      rows.map { |k, v| "#{k}：#{{ true => '支援', false => '不支援', nil => '不支援' }.fetch(v, v)}" }.join("\n")
    end

    # 選單指令：參數視窗 → 唯讀試算 → 顯示數量並確認 → 修改。使用者按「是」之前不會動模型
    # target：「分離」鈕已選好的物件 ID，不用參數視窗
    def tool(kind, target = nil)
      return puts('Claude 面板：此版 ModraUp 沒有參數視窗或確認視窗，不能用選單指令') unless ui?(:inputbox) && ui?(:messagebox)
      return UI.messagebox('已有腳本在執行，請稍後再試') if Core.busy? || @pending
      job = Tools.new(kind)
      if target
        job.target = target
      else
        ask = job.ask
        if ask[:file]
          return UI.messagebox('此版 ModraUp 沒有選檔視窗') unless ui?(:openpanel)
          ans = UI.openpanel(ask[:title], ask[:file], '')
        else
          ans = UI.inputbox(ask[:prompts], ask[:defaults], ask[:lists], ask[:title])
        end
        return if ans.nil? || ans == false || ans.empty?
        job.answer(ans)
      end
      r = record_tool("#{job.title}_試算") { job.trial }
      text = "模型：#{Core.model_info[:name]}\n\n#{short(r[:text])}"
      return UI.messagebox("#{job.title}\n\n#{text}") unless r[:status] == 'ok' && job.work?
      dirty = Core.model_info[:dirty] ? "\n\n注意：模型有未存檔的變更，建議先另存新檔" : ''
      yes = UI.messagebox("#{job.title}：試算結果（還沒有修改）\n\n#{text}#{dirty}\n\n要照這個結果修改模型嗎？", defined?(MB_YESNO) ? MB_YESNO : 4)
      return puts("Claude 面板：#{job.title} 只試算，沒有修改") unless yes == (defined?(IDYES) ? IDYES : 6)
      apply_tool(job)
    rescue Kit::Stop => e
      UI.messagebox("停止，模型未改：#{e.message}")
    rescue StandardError => e
      UI.messagebox("操作失敗：#{e.class} #{e.message}")
    end

    # 面板上方「分離」鈕：選取的群組或散面；在子群組裡編輯時就是那個群組。先離開群組，再試算、確認、拆開
    def split_tool
      return UI.messagebox('已有腳本在執行，請稍後再試') if Core.busy? || @pending
      m = Sketchup.active_model
      return UI.messagebox('沒有開啟模型') unless m
      path = (m.active_path || []).to_a
      sel = m.selection.to_a
      it = sel.find { |e| e.is_a?(Sketchup::Group) } || sel.find { |e| e.is_a?(Sketchup::Face) }
      inner = path.any? && !Kit.floors.include?(path.last)
      it = path.last if inner && (it.nil? || it.is_a?(Sketchup::Face))
      return UI.messagebox("分離結構\n\n請先選一個群組或一片散面（或進入要分離的群組），再按「分離」") unless it
      id = it.persistent_id
      return UI.messagebox(@message) if path.any? && !leave_group
      tool(:split, id)
    end

    # 面板上方「復原」鈕：退一步，和 ModraUp 的 Cmd+Z 相同。退完說明退掉了什麼
    def undo_one
      return if Core.busy? || @pending
      raise Kit::Stop, '沒有開啟模型' unless Sketchup.active_model
      Core.stale!
      @message = ''
      unless ui?(:start_timer)
        Undo.fire('Undo')
        return @message = '已送出復原一步，請看模型確認'
      end
      was = Undo.mark
      t = Time.now
      @pending = true
      @running = 'undo'
      @busy_since = (t.to_f * 1000).round
      refresh
      Undo.one { |kind| undone_one(kind, was, Time.now - t) }
    rescue Kit::Stop => e
      @pending = false
      @busy_since = @running = nil
      @message = e.message
    end

    # 紀錄裡的「復原這次執行」：退到那次執行之前
    def undo_run(key)
      return if Core.busy? || @pending
      raise Kit::Stop, '此版 ModraUp 沒有計時器，請用 ModraUp 的 Cmd+Z' unless ui?(:start_timer)
      row = Core.undoable(key)
      Core.stale!
      @message = ''
      @pending = true
      @running = 'undo'
      t = Time.now
      @busy_since = (t.to_f * 1000).round
      @out.add('mark', "▶ 復原 #{row[:script]}，共 #{Undo.left(row)} 步\n")
      refresh
      Undo.run(row, lambda { |n, all| undo_progress(n, all) }) do |status, text|
        begin
          r = Core.undo_done(row, status, text, Time.now - t)
          @out.add('mark', "■ 結束：#{status}\n")
          @edits = [@edits.to_i - 1, 0].max if status == 'ok'
          @watch.check(true)
          @chat.note("#{row[:script]}：#{text}")
          report(r)
          @message = text unless status == 'ok'
        ensure
          @pending = false
          @busy_since = @running = nil
          refresh
        end
      end
    rescue Kit::Stop => e
      @message = e.message
    end

    private

    def undone_one(kind, was, sec)
      text = Core.undo_step(was, Undo.mark, sec) if kind == :mark
      if text
        @edits = [@edits.to_i - 1, 0].max if text.include?('全部退回')
        @watch.check(true)
        @chat.note(text)
      end
      @message = text || (kind ? '已復原一步（不是面板做的修改）' : '已送出復原，但看不出模型有變。可能退的是改顏色、移動這類修改，或已經沒有可復原的步驟，請看模型確認')
      @out.add('mark', "■ #{@message}\n")
    ensure
      @pending = false
      @busy_since = @running = nil
      refresh
    end

    def undo_progress(n, all)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("undoing(#{js([n, all])})")
    end

    def ui?(name)
      defined?(UI) && UI.respond_to?(name)
    end

    def html?
      defined?(UI::HtmlDialog) ? true : false
    end

    def fallback
      puts 'Claude 面板：此版 ModraUp 不支援面板，改用 ScriptRunner.run_next'
      status
    end

    def build
      # 預設樣式會浮在 ModraUp 上方，但切到別的程式時 ModraUp 會把它隱藏；獨立視窗不會被隱藏，也不會一直在最上層
      style = @window && UI::HtmlDialog.const_defined?(:STYLE_WINDOW) ? { :style => UI::HtmlDialog::STYLE_WINDOW } : {}
      d = UI::HtmlDialog.new({ :dialog_title => "Claude 面板 v#{VERSION}", :preferences_key => 'modraup_claude.script_runner', :width => @log_on ? 860 : 460, :height => 680, :resizable => true }.merge(style))
      d.add_action_callback('ready') do |_|
        refresh
        push_log(true)
        d.execute_script("restoreText(#{JSON.generate(@typed).gsub('</', '<\\/').gsub("\u2028", '\\u2028').gsub("\u2029", '\\u2029')})") if @typed
        @typed = nil
      end
      d.add_action_callback('toggle_window') { |_, text| later { toggle_window(text.to_s) } }
      d.add_action_callback('toggle_log') { |_, json| toggle_log(JSON.parse(json.to_s)) }
      d.add_action_callback('layout') { |_, text| keep_layout(text.to_s) }
      d.add_action_callback('widen') { |_, json| widen(JSON.parse(json.to_s)) }
      d.add_action_callback('clear_log') { |_| @out.clear; @dialog.execute_script('logClear()') if @dialog }
      d.add_action_callback('run_script') { |_, json| a = JSON.parse(json.to_s); a['approve'] ? approve(a['id'].to_s, a['leave'] == true) : run_card(a) }
      d.add_action_callback('skip_script') { |_, id| skip(id.to_s) }
      d.add_action_callback('chat') { |_, json| chat_action(JSON.parse(json.to_s)) }
      d.add_action_callback('open_folder') { |_| open_folder }
      d.add_action_callback('undo') { |_| later { undo_one } }
      d.add_action_callback('undo_run') { |_, key| later { undo_run(key.to_s) } }
      d.add_action_callback('split') { |_| later { split_tool } }
      d.set_html(Asset.read(File.join(ROOT, 'panel.html')))
      d
    end

    def run_card(a)
      id = a['id'].to_s
      return refresh if foreign(@chat.case_of(id), a)
      execute(id, a['values'], a['leave'] == true)
    end

    # 卡片是別案的就回傳那一案的名稱；有一邊不知道就不判斷
    def other_case(from)
      now = @chat.now_case
      from unless from.empty? || now.empty? || from == now
    end

    # 別案的卡片要看過警告才執行。面板按鍵已經會問，這裡擋的是畫面還沒更新、模型剛換掉的情況
    def foreign(from, a)
      return false if a['other'] == true || !other_case(from)
      @message = "這支是「#{from}」的腳本，目前開的是「#{@chat.now_case}」，沒有執行。看過卡片上的警告再按"
      true
    end

    # 先讓面板顯示「執行中」，再開始執行
    # leave：使用者按的是「離開群組並執行」
    # real：使用者看過試算後按「同意並正式執行」
    def execute(id, values = nil, leave = false, real = false)
      return if Core.busy? || @pending
      return refresh if leave && !leave_group
      @chat.remember(id, values)
      @pending = true
      @running = id
      @busy_since = (Time.now.to_f * 1000).round
      it = Core.find(id)
      @out.add('mark', "▶ 開始執行 #{it ? it[:name] : id}\n")
      refresh
      push_log(true)
      timed = ui?(:start_timer)
      work = lambda { follow(id, Time.now) { Core.run(id, values || {}, real, timed) } }
      timed ? UI.start_timer(0.1, false) { work.call if @pending } : work.call
    end

    # 選單指令正式修改：和腳本一樣分段執行，先開面板讓使用者看得到進度與「停止腳本」
    def apply_tool(job)
      @pending = true
      @running = 'menu'
      @busy_since = (Time.now.to_f * 1000).round
      @out.add('mark', "▶ 開始執行 #{job.title}\n")
      html? ? show : refresh
      timed = ui?(:start_timer)
      done = lambda { |r| UI.messagebox("#{job.title}\n\n#{short(r[:text])}") }
      work = lambda { follow('menu', Time.now, done) { Core.tool(job.title, timed) { job.apply } } }
      timed ? UI.start_timer(0.1, false) { work.call if @pending } : work.call
    end

    # 執行一批並處理結果。分段執行（MK.each_step）時，批與批之間交還給 ModraUp，面板才能更新和收到「停止」
    # done：全部結束、狀態清好後才呼叫
    def follow(id, t, done = nil)
      going = false
      r = yield
      if r[:status] == 'running'
        going = true
        show_progress
        UI.start_timer(0.05, false) { follow(id, t, done) { Core.advance } if @running == id }
        return
      end
      @out.add('mark', "■ 結束：#{r[:status]}，#{(Time.now - t).round(1)} 秒\n")
      push_log(true)
      changed(id == 'menu' ? r.merge(:mode => 'modify') : r)
      @watch.check(true)
      report(r)
      # 只有真的執行過（有紀錄檔）才回傳給 Claude
      @chat.script_done(id, r[:status], r[:text], context, r[:log], r[:phase]) if r[:log] && @chat.mine?(id)
    ensure
      unless going
        @pending = false
        @busy_since = @running = nil
        watch
        refresh
        done.call(r) if done && r
      end
    end

    # 只更新進度，不重畫整個面板
    def show_progress
      push_log
      return unless @dialog && @dialog.visible?
      now = Time.now
      return if @progress_sent && now - @progress_sent < 0.25
      @progress_sent = now
      @dialog.execute_script("progress(#{js(Core.progress)})")
    end

    def js(x)
      JSON.generate(x).gsub('</', '<\\/').gsub("\u2028", '\\u2028').gsub("\u2029", '\\u2029')
    end

    # 看過試算結果後同意正式執行。內容、參數、模型都要和試算時相同
    def approve(id, leave = false)
      return if Core.busy? || @pending
      return refresh if leave && !leave_group
      @message = ''
      item, values = @chat.approve(id)
      execute(item[:id], values, false, true)
    rescue Kit::Stop => e
      @message = e.message
      refresh
    end

    # 記錄修改成功但還沒存檔的次數
    def changed(r)
      return unless r[:mode] == 'modify' && r[:status] == 'ok' && r[:phase] != 'trial'
      @edits = 0 unless @edits_on == Core.model_path
      @edits_on = Core.model_path
      @edits = @edits.to_i + 1
    end

    def unsaved
      return 0 unless @edits_on == Core.model_path
      @edits = 0 unless Core.model_info[:dirty]
      @edits.to_i
    end

    # 存檔。name 是使用者在確認鍵上看到的檔名，和現在開的模型不同就不存
    def save_model(name)
      m = Sketchup.active_model
      path = Core.model_path
      raise '沒有開啟模型' unless m
      raise '這個模型還沒有檔名，請用 ModraUp 的「另存新檔」' if path.empty?
      raise '腳本執行中，等結束再存檔' if Core.busy? || @pending
      raise "目前開的是「#{File.basename(path)}」，不是「#{name}」，沒有存檔" unless File.basename(path) == name
      was = File.file?(path) ? File.mtime(path) : nil
      m.save(path)
      # 不看回傳值，直接確認檔案有更新
      raise '沒有確認到檔案更新，請用 ModraUp 自己的存檔再存一次' unless File.file?(path) && File.mtime(path) != was
      @edits = 0
      @chat.note("已存檔：#{name}")
    end

    # 備份：另存一份帶時間的副本到模型旁邊的「備份」資料夾，包含還沒存檔的變更；不動原檔，目前開的仍是原檔
    def backup_model
      m = Sketchup.active_model
      path = Core.model_path
      raise '沒有開啟模型' unless m
      raise '這個模型還沒有檔名，請先用 ModraUp 的「另存新檔」' if path.empty?
      raise '腳本執行中，等結束再備份' if Core.busy? || @pending
      raise '這個版本的 ModraUp 不能另存副本，請用「另存新檔」備份' unless m.respond_to?(:save_copy)
      ext = File.extname(path)
      dir = File.join(File.dirname(path), '備份')
      FileUtils.mkdir_p(dir)
      copy = File.join(dir, "#{File.basename(path, ext)}_備份_#{Time.now.strftime('%Y%m%d_%H%M%S')}#{ext}")
      was = File.file?(path) ? File.mtime(path) : nil
      m.save_copy(copy)
      # 不看回傳值，直接確認檔案
      raise '沒有產生備份檔，請用 ModraUp 的「另存新檔」備份' unless File.file?(copy) && File.size(copy) > 0
      raise "備份檔已產生，但目前開的檔案變成「#{File.basename(Core.model_path)}」，請重新開啟「#{File.basename(path)}」" unless Core.model_path == path
      note = "已備份：備份/#{File.basename(copy)}（#{(File.size(copy) / 1_048_576.0).round(1)} MB）"
      note += '。注意：原檔的時間也變了，請確認原檔內容' if was && File.mtime(path) != was
      @chat.note(note)
    end

    # 目前模型要用的修圖指示：MD/修圖指示_通用.md 每個模型都用，再加 MD/修圖指示_<模型檔名開頭>.md（多個符合時用開頭最長的）
    def guide_files
      dir = File.join(BASE, 'MD')
      return [] unless File.directory?(dir)
      model = nfc(File.basename(Core.model_path))
      all = Dir.children(dir).map { |n| [n, nfc(n)[/\A修圖指示_(.+)\.md\z/, 1]] }.select { |_, k| k }
      own = all.select { |_, k| k != '通用' && model.start_with?(k) }.max_by { |_, k| k.size }
      [all.find { |_, k| k == '通用' }, own].compact.map { |n, _| File.join(dir, n) }
    end

    # macOS 的檔名可能是拆開的組字，統一後才能比對
    def nfc(text)
      Kit.u(text).unicode_normalize
    rescue LoadError
      Kit.u(text)
    end

    def open_guide
      fs = guide_files
      raise '沒有修圖指示。檔名要是 modraup/MD/修圖指示_通用.md 或 修圖指示_<模型檔名開頭>.md' if fs.empty?
      system('/usr/bin/open', *fs) or raise '打不開指示檔'
    end

    # 複製訊息原文。面板裡的網頁不一定能用剪貼簿，所以交給 macOS
    def copy_text(text)
      IO.popen({ 'LC_CTYPE' => 'UTF-8' }, ['/usr/bin/pbcopy'], 'w') { |io| io.write(text.to_s) }
    end

    # 朗讀；再按一次同一則就停止
    def speak(mid, text)
      same = @speaking && @speaking[1] == mid
      hush
      return if same
      # 程式碼、表格線與記號不念
      say = text.to_s.gsub(/^\s*```.*?^\s*```/m, '（程式碼略過）').gsub(/^\s*\|?[\s:|-]+$/, '').gsub(/\[([^\]]*)\]\([^)]*\)/, '\1').gsub(/[*`#|>]+/, ' ').strip
      return if say.empty?
      file = File.join(BASE, 'chat', 'speak.txt')
      File.write(file, say)
      @speaking = [Process.spawn('/usr/bin/say', '-f', file, :in => File::NULL, :out => File::NULL, :err => File::NULL), mid]
    end

    def hush
      return unless speaking
      Process.kill('TERM', @speaking[0])
      Process.detach(@speaking[0])
      @speaking = nil
    rescue Errno::ESRCH
      @speaking = nil
    end

    # 正在朗讀的訊息編號；念完就清掉
    def speaking
      return unless @speaking
      @speaking = nil if Process.waitpid(@speaking[0], Process::WNOHANG)
      @speaking && @speaking[1]
    rescue Errno::ECHILD
      @speaking = nil
    end

    # 面板記住的設定（文字）
    def saved(key)
      defined?(Sketchup) && Sketchup.respond_to?(:read_default) ? Sketchup.read_default('modraup_claude.script_runner', key, '').to_s : ''
    end

    def keep(key, value)
      Sketchup.write_default('modraup_claude.script_runner', key, value) if Sketchup.respond_to?(:write_default)
    end

    # 右欄與旁聊的位置，由面板決定內容，這裡只負責記住
    def keep_layout(text)
      return unless text =~ /\A[\w=;.-]{0,300}\z/
      @layout = text
      keep('layout', text)
    end

    # 開關右欄時面板跟著加寬或縮回
    def widen(a)
      w, h, by = %w[w h by].map { |k| a[k].to_i }
      @dialog.set_size([w + by, 380].max, h) if @dialog.respond_to?(:set_size) && w > 0 && h > 0
    end

    def open_flow
      f = @flow.path or raise '還沒有流程清單'
      system('/usr/bin/open', f) or raise '打不開流程清單'
    end

    def leave_group
      m = Sketchup.active_model
      m.active_path = nil if m && m.active_path
      return true if m && (m.active_path || []).empty?
      @message = '沒有成功離開群組，請按 Esc 回到最外層再執行'
      false
    rescue StandardError => e
      @message = "無法離開群組（#{e.message}），請按 Esc 回到最外層再執行"
      false
    end

    # 唯讀與試算腳本直接再跑；會修改的、或 drafts 內容已更新的，先回到待執行讓使用者看過再按
    def rerun(a)
      return if Core.busy? || @pending
      from = @chat.case_of(a['id'].to_s)
      it = @chat.rerun(a['id'].to_s)
      @chat.remember(it[:id], a['values']) if it
      return if it && careful(it, a)
      return if it && (it[:mode] == 'read' || it[:trial]) && foreign(from, a)
      execute(it[:id], a['values'], a['leave'] == true) if it && (it[:mode] == 'read' || it[:trial]) && !it[:changed]
    end

    # 「腳本與紀錄」的再跑一次。對話裡有這張卡就用那張卡（結果會傳回 Claude），沒有就放進佇列直接執行
    def rerun_log(a)
      return if Core.busy? || @pending
      row, src = Core.again(a['key'].to_s)
      return rerun(a.merge('id' => row[:sid])) if @chat.mine?(row[:sid])
      return if foreign(Chat.case_name(row[:model]), a)
      fresh = Core.draft(row[:script])
      it = Core.enqueue(row[:script], fresh || src)
      if fresh && fresh != src
        @message = "drafts 裡的「#{row[:script]}」有新版，已放到待執行，看過再按"
        return
      end
      return if careful(it, a)
      execute(it[:id], a['values'], a['leave'] == true)
    end

    # 舊卡片沒有「會動到電腦」的標示；按的人沒看過警告時，先放回待執行，不直接跑
    def careful(it, a)
      return false if !it[:pc] || a['pc'] == true
      @message = "「#{it[:name]}」可能會動到電腦，已放回待執行，看過警告再按"
      true
    end

    def skip(id)
      r = Core.skip(id)
      report(r)
      @chat.script_done(id, 'skipped', '', '') if r[:log]
      refresh
    end

    # 面板對話區的所有動作
    def chat_action(a)
      @message = '' if a['do'].to_s.start_with?('flow_', 'rerun_log')
      case a['do']
      when 'send' then @chat.send_text(a['text'], context)
      when 'answer' then @chat.answer(a['id'], a['choice'], a['answers'], a['note'])
      when 'stop' then @chat.stop
      when 'resume' then @chat.resume
      when 'halt' then Core.halt
      when 'new'
        @side.close
        @chat.reset
      when 'case_open', 'case_new'
        return if Core.busy? || @pending || @chat.running?
        @side.close
        a['do'] == 'case_open' ? @chat.open_history(a['id']) : @chat.reset
      when 'case_bind' then @chat.bind_case
      when 'case_stay' then @chat.stay
      when 'rerun' then rerun(a)
      when 'rerun_log' then rerun_log(a)
      when 'flow_pick' then @flow.pick(a['name'])
      when 'flow_check' then @flow.check(a['name'], a['line'].to_i, a['text'].to_s, a['done'] == true)
      when 'flow_add' then @flow.add(a['name'], a['text'])
      when 'flow_open' then open_flow
      when 'compact' then @chat.compact
      when 'save' then later { save_model(a['name'].to_s) }
      when 'backup' then later { backup_model }
      when 'guide' then open_guide
      when 'copy' then copy_text(said(a)['text'])
      when 'pin' then @chat.pin(a['mid'])
      when 'speak' then speak(a['mid'], said(a)['text'])
      when 'side_open' then @side.open_from(@chat, said(a))
      when 'side_ask' then @side.ask_side(a['text'])
      when 'side_stop' then @side.stop
      when 'side_close' then @side.close
      when 'dismiss' then @watch.dismiss
      when 'update_check' then @update.check
      when 'update_get' then later { @update.state == :ready ? @update.install : @update.download }
      when 'update_skip' then @update.skip
      when 'update_back' then later { @update.restore }
      when 'update_show' then @update.reveal
      when 'update_auto' then Settings['自動檢查新版'] = a['value'] == true
      when 'open'
        @side.close
        @chat.open_history(a['id'])
      when 'config' then @chat.configure(a['key'], a['value'])
      when 'upload' then @chat.attach_data(a['name'], a['data'])
      when 'detach' then @chat.detach(a['index'].to_i)
      when 'pick' then later { pick_file }
      when 'folder' then later { pick_folder }
      when 'shot' then shot
      end
      watch
      refresh
    rescue StandardError => e
      @message = "操作失敗：#{e.message}"
      refresh
    end

    def said(a)
      @chat.find_message(a['mid']) or raise '找不到這則訊息'
    end

    # 系統選檔視窗要等面板的回呼結束後再開
    def later
      UI.start_timer(0.1, false) do
        begin
          yield
        rescue StandardError => e
          @message = "操作失敗：#{e.message}"
        end
        refresh
      end
    end

    def pick_file
      path = UI.openpanel('選擇要給 Claude 的檔案', '', '')
      @chat.attach(path.to_s) if path
    end

    def pick_folder
      return @message = '這個版本的 ModraUp 沒有選資料夾視窗' unless ui?(:select_directory)
      path = UI.select_directory(:title => '選擇 Claude 的工作資料夾', :directory => @chat.config['folder'])
      @chat.configure('folder', path.to_s) if path
    end

    # 把目前的 3D 畫面存成圖片並附加
    def shot
      path = @chat.attachment_path('模型畫面.png')
      Sketchup.active_model.active_view.write_image(path, 1600, 1000)
      raise '沒有產生圖片' unless File.file?(path)
      @chat.attach(path)
    end

    # 給 Claude 的現況：模型、編輯狀態、選取物件（最多列 8 個）
    def context
      m = Sketchup.active_model
      return '沒有開啟模型' unless m
      info = Core.model_info
      out = ["模型：#{info[:name]}#{info[:dirty] ? '（有未存檔的變更）' : ''}"]
      kase = @chat.case_info
      out << "注意：這段對話原本是「#{kase[:own]}」，現在開的是「#{kase[:now]}」。不要沿用「#{kase[:own]}」的樓層、圖層、尺寸與判斷規則，需要的先查" unless kase[:own].empty? || kase[:now].empty? || kase[:own] == kase[:now]
      path = m.active_path
      path = nil if path && path.empty?
      out << "正在編輯：#{path ? path.map { |e| label(e) + pid(e) }.join(' > ') : '最外層'}"
      sel = m.selection.to_a
      kinds = sel.group_by { |e| e.class.name.split('::').last }.map { |k, v| "#{k} #{v.size}" }.join('、')
      out << "選取：#{sel.empty? ? '無' : kinds}"
      sel.first(8).each { |e| out << "- #{label(e)}#{pid(e)}#{size(e, path)}" }
      g = @chat.guide_info
      out << "修圖指示：#{g[:name]}（#{g[:time]} 版）已在系統提示，寫腳本前照它檢查" if g
      flow = @flow.brief
      out << flow if flow
      warn = @watch.check(true)
      out << "結構提醒：#{warn}" unless warn.empty?
      gone = Core.history.select { |r| r[:undone] }.first(3)
      out << "使用者已復原：#{gone.map { |r| "#{r[:script]}（#{r[:time]}）" }.join('、')}，這些修改已不在模型裡" if gone.any?
      out.join("\n")
    rescue StandardError => e
      "（讀取模型狀態失敗：#{e.message}）"
    end

    def label(e)
      name = e.respond_to?(:name) ? e.name.to_s : ''
      kind = e.class.name.split('::').last
      layer = e.respond_to?(:layer) && e.layer ? "｜圖層 #{e.layer.name}" : ''
      "#{kind}#{name.empty? ? '' : "「#{name[0, 80]}」"}#{layer}"
    end

    # 永久 ID，腳本用 MK.find_pid(ID) 找回
    def pid(e)
      e.respond_to?(:persistent_id) ? "｜ID #{e.persistent_id}" : ''
    end

    def size(e, inside)
      return '' unless e.respond_to?(:bounds)
      a, b = [e.bounds.min, e.bounds.max].map { |p| [p.x, p.y, p.z].map { |v| (v.to_f * 25.4).round(1) } }
      "｜範圍 mm（#{inside ? '群組編輯中，可能是群組或世界座標' : '最外層座標'}）#{a.join(', ')} ～ #{b.join(', ')}"
    end

    # 等 Claude 回覆時每 0.2 秒讀一次，有新內容才重畫面板；回覆結束就關掉這個計時器
    def watch
      return if @chat_timer || !(@chat.running? || @side.running?)
      return unless ui?(:start_timer)
      @chat_timer = UI.start_timer(0.2, true) do
        begin
          refresh if @chat_timer && [@chat, @side].map(&:poll).any?
        rescue StandardError => e
          puts "Claude 面板：讀取回覆失敗（#{e.message}）"
          [@chat, @side].each(&:stop)
        ensure
          unless @chat.running? || @side.running?
            UI.stop_timer(@chat_timer) if @chat_timer && ui?(:stop_timer)
            @chat_timer = nil
            refresh
          end
        end
      end
    end

    def report(r)
      @message = r[:log] ? '' : r[:text]
      # 腳本輸出已經即時送到輸出窗，這裡只印到主控台
      @out.mute do
        puts r[:text]
        puts "Claude 面板：#{r[:status]}#{r[:log] ? "，紀錄 #{r[:log]}" : ''}"
      end
      @known = Core.waiting.map { |x| x[:id] }
      refresh
      r[:status]
    end

    def record_tool(name, &blk)
      @out.add('mark', "▶ 開始執行 #{name}\n")
      r = Core.tool(name, &blk)
      @out.add('mark', "■ 結束：#{r[:status]}\n")
      push_log(true)
      report(r)
      r
    end

    # 確認視窗放不下太長的內容，完整結果看輸出窗或紀錄
    def short(text, max = 24)
      lines = text.lines.map { |l| l.chomp[0, 160] }
      lines.size > max ? (lines.first(max) << "…（共 #{lines.size} 行，完整內容在「腳本與紀錄」）").join("\n") : lines.join("\n")
    end

    # 把新的輸出送到面板；腳本執行中每 0.2 秒最多送一次，all 為 true 時送全部（剛開面板）
    def push_log(force = false, all = false)
      return unless @dialog && @dialog.visible? && @log_on
      now = Time.now
      return if !force && @log_sent && now - @log_sent < 0.2
      @log_sent = now
      items = all ? (@out.take; @out.entries) : @out.take
      return if items.empty? && !all
      js = JSON.generate(items).gsub('</', '<\\/').gsub("\u2028", '\\u2028').gsub("\u2029", '\\u2029')
      @dialog.execute_script(all ? "logInit(#{js})" : "logAdd(#{js})")
    rescue StandardError
      nil
    end

    # 開關輸出窗；面板跟著加寬或縮回
    def toggle_log(a)
      @log_on = !@log_on
      Sketchup.write_default('modraup_claude.script_runner', 'log_on', @log_on) if Sketchup.respond_to?(:write_default)
      w = a['w'].to_i
      h = a['h'].to_i
      @dialog.set_size([w + (@log_on ? 400 : -400), 380].max, h) if @dialog.respond_to?(:set_size) && w > 0 && h > 0
      refresh
      push_log(true, true) if @log_on
    end

    # 樣式要在建立時指定，所以關掉重開；輸入到一半的文字帶過去
    def toggle_window(text)
      @window = !@window
      Sketchup.write_default('modraup_claude.script_runner', 'window', @window) if Sketchup.respond_to?(:write_default)
      @typed = text
      @dialog.close if @dialog
      @dialog = nil
      show
    end

    # 正在編輯的群組名稱；在最外層時為空字串
    def editing
      m = Sketchup.active_model
      path = m && m.active_path
      return '' if path.nil? || path.empty?
      n = Kit.name(path.last)
      n.empty? ? '群組' : n
    rescue StandardError
      ''
    end

    def refresh
      return unless @dialog && @dialog.visible?
      state = { :version => VERSION, :base => BASE, :model => Core.model_info.merge(:editing => editing), :alert => @watch.text, :window => @window, :trials => Core.trials, :unsaved => unsaved, :busy => Core.busy? || !!@pending, :busy_since => @busy_since, :running => @running, :progress => Core.progress, :message => @message.to_s, :log_on => @log_on,
                :queue => Core.waiting.map { |x| x.reject { |k, _| k == :path }.merge(:chat => @chat.mine?(x[:id]), :case => @chat.case_of(x[:id])) }, :history => Core.rows.map { |r| r.merge(:case => @chat.mine?(r[:sid]) ? @chat.case_of(r[:sid]) : Chat.case_name(r[:model])) }, :undoing => @running == 'undo',
                :chat => @chat.view, :side => @side.view, :flow => @flow.view, :layout => @layout, :update => @update.view, :speaking => speaking, :can_backup => !Core.model_path.empty?, :pick => ui?(:openpanel) }
      @dialog.execute_script("render(#{JSON.generate(state).gsub('</', '<\\/').gsub("\u2028", '\\u2028').gsub("\u2029", '\\u2029')})")
      push_log
    end

    def start_refresh
      return if @timer || !ui?(:start_timer)
      @timer = UI.start_timer(2, true) { tick }
    end

    # 有新腳本時開啟面板提醒；出錯就停止更新，不影響手動操作
    def tick
      return if @timer.nil? || Core.busy? || @pending
      @watch.check
      update_step
      @chat.sync_drafts
      ids = Core.waiting.map { |x| x[:id] }
      fresh = (ids - @known).reject { |i| @chat.mine?(i) }
      @known = ids
      fresh.any? && html? ? show : refresh
    rescue StandardError => e
      UI.stop_timer(@timer) if ui?(:stop_timer)
      @timer = nil
      puts "Claude 面板：清單更新已停止（#{e.message}），可用 ScriptRunner.show 重新開啟面板"
    end

    # 下載並檢查完就接著安裝；使用者已經按過「更新」
    def update_step
      @update.install if @update.poll && @update.state == :ready
    rescue StandardError => e
      @message = "更新沒有完成：#{e.message}"
    end

    def add_menu
      return unless ui?(:menu)
      sub = UI.menu('Plugins').add_submenu('Claude 面板')
      sub.add_item('功能總覽') { Hub.show } if html?
      sub.add_item('開啟面板') { show }
      sub.add_item('執行下一支（跳視窗確認）') { run_next }
      sub.add_item('狀態') { status }
      sub.add_separator if sub.respond_to?(:add_separator)
      Tools::LIST.each { |kind, title| sub.add_item("#{title}…") { tool(kind) } }
    rescue StandardError => e
      puts "Claude 面板：選單建立失敗（#{e.message}），請用 ScriptRunner.show"
    end
  end

  unless defined?(@booted) && @booted
    @booted = true
    boot
  end
end
