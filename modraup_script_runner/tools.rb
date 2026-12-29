# 選單指令的內容：參數、試算、修改。不含視窗，視窗流程在 main.rb。
module ScriptRunner
  class Tools
    LIST = { :pack => '散面分類包群組', :merge => '三角形併四邊形', :pipes => '圓管整理', :overlay => '匯入/更新 疊圖' }.freeze
    # 不放進選單：面板上方的「分離」鈕，對象是目前選取的群組或散面
    BUTTONS = { :split => '分離結構' }.freeze
    TIPS = { :pack => '結構方塊依柱、梁、牆、樓板分類，包成群組', :merge => '三角形兩兩併成四邊形，面積不變', :pipes => '一次一層，把散面的直管重畫成圓柱', :overlay => '程式直接匯入並放在原點，已有舊的就換掉' }.freeze
    ALL = '全部樓層'
    COLORS = { '已確認三色（綠、海藍、深紫紅）' => Kit::Pipes::CONFIRMED, '全部 14 種管色' => Kit::Pipes::ALL }.freeze
    # 已決定維持三角形的樓層，選「全部樓層」時不處理
    KEEP_TRI = %w[GL].freeze
    PIPES = 10 # 圓管整理每段幾件

    # 紀錄清單用的一句說明；名稱可帶「_試算」
    def self.about(name)
      k = LIST.merge(BUTTONS).key(name.to_s.sub(/_試算\z/, ''))
      k == :split ? '把選取的群組或散面依牆、樓板、梁、柱拆成獨立群組' : TIPS[k].to_s
    end

    attr_reader :title
    attr_accessor :target # 分離結構：選取物件的永久 ID

    def initialize(kind)
      @kind = kind
      @title = LIST.merge(BUTTONS).fetch(kind)
    end

    # 參數視窗的內容；模型不對時直接停止
    def ask
      m = Kit.guard!
      return { :title => "#{@title}：選擇要匯入的模型檔", :file => File.dirname(m.path.to_s) } if @kind == :overlay
      names = Kit.floors.map { |f| Kit.name(f) }
      # FS 的大底另有規則，已經做完
      names.delete('FS') if @kind == :pack
      Kit.stop!('找不到樓層群組') if names.empty?
      # 圓管整理一次一層，方便逐層檢查
      list = @kind == :pipes ? names : [ALL] + names
      rows = [['樓層', list[0], list.join('|')]]
      case @kind
      when :pack then rows += [['最多面數（片）', 60, ''], ['最大尺寸至少（m）', 0.5, ''], ['最薄一邊至少（m）', 0.2, '']]
      when :merge then rows << ['單一群組超過幾對就略過', 20_000, '']
      when :pipes then rows += [['顏色', COLORS.keys[0], COLORS.keys.join('|')]]
      end
      @choices = list
      { :title => @title, :prompts => rows.map { |r| r[0] }, :defaults => rows.map { |r| r[1].to_s }, :lists => rows.map { |r| r[2] } }
    end

    def answer(a)
      return @overlay = Kit::Overlay.new(a) if @kind == :overlay
      pick = a[0].to_s.strip
      Kit.stop!("沒有「#{pick}」這個樓層") unless @choices.include?(pick)
      @names = pick == ALL ? @choices - [ALL] - (@kind == :merge ? KEEP_TRI : []) : [pick]
      case @kind
      when :pack then @opt = { :max_faces => number(a[1]).to_i, :min_big => number(a[2]), :min_thin => number(a[3]) }
      when :merge then @max = number(a[1]).to_i
      when :pipes
        @colors = COLORS[a[1].to_s] || Kit.stop!("沒有「#{a[1]}」這個顏色選項")
      end
    end

    # 唯讀試算；記下數量供修改時核對
    def trial
      Kit.guard!
      @plan = {}
      send("trial_#{@kind}")
    end

    def work?
      @plan.any?
    end

    # 包群組、併四邊形、圓管整理都分段登記（Kit.each_step），由執行器一段一段做，可以中途停止
    def apply
      Kit.guard!
      send("apply_#{@kind}")
    end

    private

    def number(v)
      f = Float(v.to_s.strip)
      f > 0 ? f : Kit.stop!("「#{v}」要大於 0")
    rescue ArgumentError
      Kit.stop!("「#{v}」不是數字")
    end

    def floors
      @names.map { |n| Kit.floor(n) }
    end

    def trial_pack
      floors.each do |fl|
        plan = Kit.pack_plan(fl, @opt)
        lack = Kit::KINDS.reject { |k| Sketchup.active_model.layers["#{plan[:floor]}_#{k}"] }
        if plan[:list].any? && lack.any?
          Kit.say "#{plan[:floor]}：缺標記 #{lack.join('、')}，不處理"
          next
        end
        Kit.say "#{plan[:floor]}：#{Kit.pack_text(plan)}"
        @plan[plan[:floor]] = plan[:key] if plan[:list].any?
      end
      Kit.say '沒有可以包群組的結構方塊' if @plan.empty?
    end

    # 每層一步；一層停止不影響其他層
    def apply_pack
      done = 0
      Kit.each_step(@plan.map { |fname, key| { :name => fname, :key => key } }) do |x|
        begin
          r = Kit.pack_blocks(Kit.floor(x[:name]), @opt, x[:key])
          done += 1
          Kit.say "#{x[:name]}：完成 #{Kit.pack_text(r)}#{r[:dup] > 0 ? "；併掉重複面 #{r[:dup]} 片" : ''}"
        rescue StandardError => e
          Kit.say "#{x[:name]}：停止，這層未改：#{Kit.u(e.message)}"
        end
      end
      Kit.last_step { summary(done, @plan.size, '層') }
    end

    def trial_merge
      Kit.each_def(floors) do |fl, defs|
        pairs = big = shared = groups = 0
        defs.each do |d|
          n = Kit.tri_pairs(d[:defn], d[:scale]).size
          next if n.zero?
          if d[:shared] then shared += 1
          elsif n > @max then big += 1
          else
            @plan[d[:defn]] = n
            pairs += n
            groups += 1
          end
        end
        Kit.say "#{Kit.name(fl)}：#{groups} 個群組、可併 #{pairs} 對#{shared > 0 ? "；共用元件略過 #{shared}" : ''}#{big > 0 ? "；超過 #{@max} 對略過 #{big}" : ''}"
      end
      Kit.say '沒有可以併的三角形' if @plan.empty?
    end

    # 每個定義一步；失敗只取消該定義並列出原因
    def apply_merge
      list = []
      Kit.each_def(floors) do |fl, defs|
        mine = defs.select { |d| @plan[d[:defn]] }
        mine.each { |d| list << { :name => "#{Kit.name(fl)}｜#{Kit.u(d[:defn].name)}", :floor => Kit.name(fl), :d => d, :last => d.equal?(mine.last) } }
      end
      done = fails = 0
      sum = Hash.new(0)
      Kit.each_step(list) do |x|
        d = x[:d]
        r = Kit.merge_tris(d[:defn], d[:scale], "#{x[:floor]} 三角面併四邊形", @plan[d[:defn]])
        if r[:error]
          sum[:fail] += 1
          fails += 1
          Kit.say "  取消：#{"#{x[:name]}｜計畫 #{r[:pairs]} 對｜#{r[:error]}"[0, 320]}" if fails <= 15
        else
          done += 1
          sum[:ok] += 1
          [:merged, :patched, :skipped, :extra].each { |k| sum[k] += r[k] }
        end
        next unless x[:last]
        Kit.say "#{x[:floor]}：完成 #{sum[:ok]} 個群組、取消 #{sum[:fail]}｜併 #{sum[:merged]} 對、補回三角形 #{sum[:patched]} 對、略過 #{sum[:skipped]} 對#{sum[:extra] > 0 ? "、多 #{sum[:extra]} 片（面積不變）" : ''}"
        sum.clear
      end
      Kit.last_step { summary(done, @plan.size, '個群組') }
    end

    def trial_pipes
      floors.each do |fl|
        r = Kit.pipe_plan(fl, @colors)
        Kit.say "#{r[:floor]}：直管重畫 #{r[:straight]} 支、只隱藏線條 #{r[:other]} 件（散面共 #{r[:moved]} 片）；已包好但未整理的管子群組 #{r[:groups]} 個"
        Kit.say "  顏色：#{tally(r[:colors])}" if r[:colors].any?
        Kit.say "  不動的散面：#{tally(r[:left])}" if r[:left].any?
        Kit.say '  直管重畫後會刪除原來的三角面（尺寸與位置核對通過才刪，可以復原）' if r[:straight] + r[:groups] > 0
        @plan[r[:floor]] = r[:key] if r[:straight] + r[:other] + r[:groups] > 0
      end
      Kit.say '沒有要整理的管子' if @plan.empty?
    end

    # 每 PIPES 件一步；不符只取消那一批，對半找出有問題的那一件，其他照做
    def apply_pipes
      @plan.each do |fname, key|
        pipes = Kit::Pipes.new(Kit.floor(fname), @colors)
        items = pipes.start(key)
        bad = []
        work = lambda do |x|
          err = Kit.try_op("#{fname} 圓管整理") { pipes.work(x[:items]) }
          next unless err
          if x[:items].size > 1
            Kit.insert(x[:items].each_slice((x[:items].size + 1) / 2).map { |y| { :name => fname, :items => y } }, &work)
          else
            bad << err
          end
        end
        Kit.each_step(items.each_slice(PIPES).map { |y| { :name => fname, :items => y } }, &work)
        Kit.last_step do
          s = pipes.stat
          Kit.say "#{fname}：直管重畫 #{s['直管重畫']} 支、只隱藏線條 #{s['隱藏線條']} 件；面 #{s['原面數']} → #{s['新面數']}"
          Kit.say "  取消 #{bad.size} 件（維持原狀）：#{bad.uniq.first(5).join('；')[0, 320]}" if bad.any?
          summary(items.size - bad.size, items.size, '件')
        end
      end
    end

    # 試算就是照正式流程做一次再取消，所以能不能載入、圖層會不會合併都看得到
    def trial_overlay
      was = Kit.model_size
      lines = Kit.dry("#{@title} 試算") { @overlay.swap }
      Kit.stop!("試算取消後模型沒有回到原樣（#{was.join('／')} → #{Kit.model_size.join('／')}），請按復原或不要存檔") unless Kit.model_size == was
      lines.each { |s| Kit.say s }
      @plan['疊圖'] = lines
    end

    def apply_overlay
      lines = Kit.op(@title) { @overlay.swap }
      lines.each { |s| Kit.say s }
      Kit.say '確認新元件沒問題後，舊元件可以自行刪除' if @overlay.replaced
    end

    def trial_split
      plan = Kit.struct_plan(pick)
      Kit.say Kit.struct_text(plan)
      @plan[:split] = plan[:key] if plan[:kinds].any?
    end

    def apply_split
      Kit.say Kit.struct_text(Kit.struct_split(pick, {}, @plan[:split]))
    end

    def pick
      e = Sketchup.active_model.find_entity_by_persistent_id(@target.to_i)
      e && e.valid? ? e : Kit.stop!('找不到剛才選的物件，請重新選取')
    end

    def tally(h)
      h.sort_by { |_, v| -v }.map { |k, v| "#{k} #{v}" }.join('、')
    end

    # 全部失敗才算停止；部分失敗仍是完成，明細在各行
    def summary(done, all, unit)
      Kit.say(done.zero? ? "停止，模型未改：#{all} #{unit}都沒有完成" : "完成 #{done}／#{all} #{unit}")
    end
  end
end
