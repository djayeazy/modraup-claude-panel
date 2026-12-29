# 復原：等於 ModraUp 自己的「復原」。每次 MK.op 提交前在模型寫一個標記「執行編號:第幾步」，標記會跟著復原退回，
# 所以「復原這次執行」一步一步退，看到標記離開這次執行就停，不會退到之前的修改。
module ScriptRunner
  module Undo
    DICT = 'ClaudePanel'
    KEY = 'step'
    # ModraUp 只保留最近 100 步（實測：106 步只退回 100 步，模型停在中間）
    LIMIT = 100
    # 等標記改變的次數與間隔（秒）；大的步驟會佔住 ModraUp，計時器在它做完後才跑
    TRIES = 40
    GAP = 0.05

    class << self
      # 現在模型停在哪一步；沒有標記時為空字串
      def mark(m = Sketchup.active_model)
        m && m.respond_to?(:get_attribute) ? m.get_attribute(DICT, KEY).to_s : ''
      end

      def write(m, run, n)
        m.set_attribute(DICT, KEY, "#{run}:#{n}") if m.respond_to?(:set_attribute)
      end

      def fire(name)
        return if Sketchup.respond_to?(:send_action) && ["edit#{name}:", "edit#{name}"].any? { |x| Sketchup.send_action(x) != false }
        raise Kit::Stop, '此版 ModraUp 不能從面板復原，請用 ModraUp 的 Cmd+Z'
      end

      # 模型是不是停在這次執行裡（後面沒有別的修改）；是才顯示「復原這次執行」
      def last?(row, now = mark)
        !row[:undone] && left(row, now) > 0
      end

      # 這次執行還有幾步沒退；模型不是停在這次執行裡就是 0
      def left(row, now = mark)
        run, n = now.split(':')
        row[:step] && row[:step][0] == run ? n.to_i : 0
      end

      # 退到這次執行之前，結束時交出 [狀態, 說明]。每退一步交還給 ModraUp，更新畫面後再退下一步
      def run(row, tell, &done)
        run = row[:step][0]
        total = left(row)
        back(run, total, 0, tell, done)
      end

      # 退一步，結束時交出 :mark（面板做的步驟）、:size（其他修改）或 nil（看不出有變）
      def one(&done)
        was = mark
        size = Kit.model_size
        fire('Undo')
        look(was, size, TRIES / 2, done)
      end

      private

      def look(was, size, left, done)
        UI.start_timer(GAP, false) do
          if mark != was then done.call(:mark)
          elsif Kit.model_size != size then done.call(:size)
          elsif left <= 1 then done.call(nil)
          else look(was, size, left - 1, done)
          end
        end
      end

      def back(run, total, n, tell, done)
        was = mark
        return done.call('ok', "已退回 #{n} 步，回到這次執行之前") unless was.start_with?("#{run}:")
        fire('Undo')
        wait(was, TRIES) do |moved|
          if moved
            tell.call(n + 1, total)
            back(run, total, n + 1, tell, done)
          elsif n.zero?
            # 退掉的不是這次執行的步驟（之後又改過模型），或根本沒有可退的：補回去
            fire('Redo')
            done.call('stopped', '沒有復原：這次執行之後模型又改過，或已經沒有復原紀錄（例如重新開過檔案）。請先用「復原」退掉後面的修改，再試一次')
          else
            done.call('stopped', "只退回 #{n} 步（共 #{total} 步），前面的步驟已沒有復原紀錄。模型停在中間，請檢查；要還原成執行後的樣子，用 ModraUp 的「重做」")
          end
        end
      rescue StandardError => e
        done.call('error', "復原到第 #{n} 步時停止：#{e.message}")
      end

      def wait(was, left, &blk)
        UI.start_timer(GAP, false) do
          if mark != was then blk.call(true)
          elsif left <= 1 then blk.call(false)
          else wait(was, left - 1, &blk)
          end
        end
      end
    end
  end
end
