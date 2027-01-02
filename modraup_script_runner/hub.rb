# 功能總覽：工具列圖示打開的視窗，列出 Claude 面板與所有功能。只負責呼叫，功能都在原本的程式裡。
module ScriptRunner
  module Hub
    class << self
      def show
        if @ui && @ui.visible?
          @ui.bring_to_front
        else
          @ui = build
          @ui.show
        end
        nil
      end

      def items
        tools = Tools::LIST.map { |k, n| ["tool:#{k}", "#{n}…", Tools::TIPS.fetch(k)] }
        [['面板', [['panel', 'Claude 面板', '對話、執行腳本、看紀錄']]],
         ['模型整理（先試算，確認後才修改）', tools],
         ['腳本', [['next', '執行下一支腳本…', '跳視窗確認後才執行'], ['folder', '開啟 modraup 資料夾', '腳本、紀錄與資料檔都在這裡']]],
         ['狀態', [['status', '面板狀態', '版本、待執行數量'], ['check', '環境檢查', '列出這版 ModraUp 支援的功能，約 1～3 秒']]]].map { |t, r| { :title => t, :rows => r } }
      end

      # 只接受清單上有的功能；回傳要顯示在視窗下方的文字
      def run(id)
        raise Kit::Stop, '沒有這個功能，請關閉視窗再開一次' unless items.any? { |g| g[:rows].any? { |r| r[0] == id } }
        kind, name = id.split(':')
        case kind
        when 'panel' then ScriptRunner.show
        when 'next'
          return '沒有待執行的腳本' if Core.waiting.empty?
          ScriptRunner.run_next
        when 'folder' then ScriptRunner.open_folder
        when 'status' then return ScriptRunner.status_text
        when 'check' then return ScriptRunner.check_text
        when 'tool' then ScriptRunner.tool(name.to_sym)
        end
        ''
      end

      def toolbar
        return unless defined?(UI::Toolbar) && defined?(UI::Command)
        cmd = UI::Command.new('Claude 功能總覽') { show }
        cmd.tooltip = 'Claude 功能總覽'
        cmd.status_bar_text = '列出 Claude 面板和所有功能'
        own = File.join(BASE, 'icon.svg') # 想換圖示就放這個檔案，更新不會洗掉
        cmd.small_icon = cmd.large_icon = File.file?(own) ? own : File.join(ROOT, 'hub.svg')
        @bar = UI::Toolbar.new('Claude 面板')
        @bar.add_item(cmd)
        @bar.get_last_state == TB_NEVER_SHOWN ? @bar.show : @bar.restore
      rescue StandardError => e
        puts "Claude 面板：工具列建立失敗（#{e.message}），請用選單的「功能總覽」"
      end

      private

      def build
        ui = UI::HtmlDialog.new(:dialog_title => 'Claude 功能總覽', :preferences_key => 'modraup_claude.claude_hub', :width => 340, :height => 600, :resizable => true)
        ui.add_action_callback('ready') { |_| ui.execute_script("list(#{js(items)})") }
        # 功能可能會跳出選檔或確認視窗，等面板的回呼結束後再執行
        ui.add_action_callback('go') { |_, id| UI.start_timer(0.1, false) { go(ui, id.to_s) } }
        ui.set_html(Asset.read(File.join(ROOT, 'hub.html')))
        ui
      end

      def go(ui, id)
        text, bad = begin
          [run(id), false]
        rescue StandardError => e
          [e.is_a?(Kit::Stop) ? e.message : "發生錯誤：#{Kit.plain(e)}", true]
        end
        ui.execute_script("say(#{js(text.to_s)},#{bad})") if ui.visible?
      end

      def js(x)
        JSON.generate(x).gsub('</', '<\\/').gsub("\u2028", '\\u2028').gsub("\u2029", '\\u2029')
      end
    end
  end
end
