# 共用函式庫：腳本裡以 MK 呼叫（只在腳本內看得到，不佔用 ModraUp 內建外掛的 MU）。
# 只操作模型，不寫檔、不連網；唯一會讀的檔案是 MK.data 的 modraup/data/*.json。
# 查詢類不改模型；op、try_op、pack_blocks、merge_tris、merge_hidden、struct_split、clean_pipes、rebuild、set_layer、restore_layer、mark、box 會改模型。
module ScriptRunner
  module Kit
    # 預期內的停止：執行器印「停止」加原因，狀態記為 stopped
    class Stop < StandardError; end

    FLOOR = /\A(FS|B\d+F|GL|\d+FL|RF\d*)\z/
    KINDS = %w[柱 梁 牆 樓板].freeze
    BLOCK = { :max_faces => 60, :min_big => 0.5, :min_thin => 0.2 }.freeze

    class << self
      # out：目前腳本的輸出；commits：這次執行已完成的步驟數
      attr_accessor :out
      attr_reader :commits, :run_id

      def begin_run(out, params = {})
        @out = out
        @params = params
        @commits = 0
        @planned = 0
        @run_id = "#{Time.now.strftime('%Y%m%d%H%M%S%L')}-#{Process.pid}"
        @in_op = false
        @trial = false
        @dry = false
        @told = {}
        @steps = []
        @last = nil
        @body = @queued = false
        @done = @total = 0
        @warm = false
        # 上一次試算取消後，還留在記憶體的物件會讓 ModraUp 逐一搜尋 ID（1FL 列一次要 3 小時），先清掉
        GC.start
      end

      # 每次執行在第一個操作之前，把所有物件在操作外列一次（1FL 22 萬個約 0.2 秒）。
      # 第一次列出若在操作裡、操作又被取消，之後再列同一層會慢幾千倍（實測）
      def warm(limit = 5)
        return if @warm
        @warm = true
        todo = [Sketchup.active_model]
        seen = {}
        t = Time.now
        n = 0
        # 從最外層往下找，每個定義只列一次
        while (d = todo.shift)
          d.entities.each do |e|
            return say("（準備時列出所有物件超過 #{limit} 秒，沒有列完；後面可能變慢）") if (n += 1) % 100 == 1 && Time.now - t > limit
            next unless inst?(e)
            k = e.definition
            todo << k unless seen[k.persistent_id]
            seen[k.persistent_id] = true
          end
        end
        nil
      end

      # ---- 分段執行 ----

      # 長時間的工作一段一段做：整支腳本跑完後才依序執行，段與段之間面板會更新進度，使用者可以按停止。
      # 試算時每段各自取消，所以各段要互相獨立。總計寫在 MK.last_step { } 裡
      def each_step(list, &blk)
        raise ScriptError, 'MK.each_step 要寫在最外層，不能放在 MK.op、MK.dry 或另一段裡' if @in_op || !@body
        raise ScriptError, 'MK.each_step 要有區塊' unless blk
        list.to_a.each { |x| @steps << [step_name(x), x, blk] }
        @total = @steps.size
        @queued = true
        nil
      end

      # 某一段執行中才知道還有工作時，插到下一段先做（函式庫自己用）
      def insert(list, &blk)
        @steps.unshift(*list.map { |x| [step_name(x), x, blk] })
        @total += list.size
        nil
      end

      # 全部分段做完後執行一次；中途停止就不執行
      def last_step(&blk)
        raise ScriptError, 'MK.last_step 要寫在最外層，不能放在 MK.op、MK.dry 或某一段裡' if @in_op || !@body
        @queued = true
        @last = blk
        nil
      end

      # 執行器用：腳本本文
      def body
        @body = true
        yield
      ensure
        @body = false
      end

      # each_step 之後的本文比各段先跑，這時印總計或改模型順序一定是錯的
      def early!
        raise ScriptError, 'MK.each_step 之後不能再直接印結果或改模型（各段還沒開始跑），請移到 MK.last_step { } 裡' if @body && @queued
      end

      def more?
        @steps.any? || !@last.nil?
      end

      def drop_steps
        @steps = []
        @last = nil
      end

      def step!
        if @steps.any?
          _, x, blk = @steps.shift
          blk.call(x)
          @done += 1
        else
          blk = @last
          @last = nil
          blk.call
        end
      end

      def progress
        { :done => @done, :total => @total, :name => @steps.any? ? @steps[0][0] : '' }
      end

      # 腳本開頭寫「# 模式：試算」時，試算那次為 true，按「同意並正式執行」那次為 false
      def dry?
        @trial ? true : false
      end

      # 執行器用：整支腳本包在一個操作裡，結束一律取消。裡面的 MK.op 只核對、不提交，所以漏包的修改也會還原
      def rehearse
        m = Sketchup.active_model
        stop!('沒有開啟模型') unless m
        was = model_size(m)
        shown = m.layers.to_a.map { |l| [l, l.visible?] }
        warm
        @trial = true
        m.start_operation('試算', true)
        begin
          r = yield
        ensure
          m.abort_operation
          # 圖層開關不一定會跟著取消，自己還原
          shown.each { |l, v| l.visible = v if l.visible? != v }
        end
        raise "試算取消後模型沒有回到原樣（最外層物件／定義／圖層 #{was.join('／')} → #{model_size(m).join('／')}），請按復原，或不存檔重新開啟" unless model_size(m) == was
        r
      end

      def model_size(m = Sketchup.active_model)
        # 分段之間每次都會查，定義能直接取數量就不逐一列出（改過模型後逐一列出可能很慢）
        d = m.definitions
        [m.entities.length, d.respond_to?(:length) ? d.length : d.to_a.size, m.layers.to_a.size]
      end

      def say(text)
        (@out || $stdout).puts(text)
      end

      def stop!(reason)
        raise Stop, reason
      end

      # ---- 基本 ----

      # ModraUp 的名稱可能不是 UTF-8
      def u(x)
        x.to_s.dup.force_encoding('UTF-8').scrub('?')
      end

      def inst?(e)
        e.respond_to?(:definition)
      end

      def face?(e)
        e.is_a?(Sketchup::Face)
      end

      def edge?(e)
        e.is_a?(Sketchup::Edge)
      end

      def name(e)
        n = u(e.name)
        n.empty? && inst?(e) ? u(e.definition.name) : n
      end

      def layer(e)
        e.layer ? u(e.layer.name) : ''
      end

      def faces(entities)
        entities.to_a.select { |e| face?(e) }
      end

      def area(list)
        list.inject(0.0) { |s, f| s + f.area }
      end

      # 群組縮放比例（Transformation 沒有 xscale）
      def scale(t)
        a = t.to_a
        Math.sqrt(a[0]**2 + a[1]**2 + a[2]**2)
      end

      # 腳本開頭「# 參數：樓層=B1F｜厚度=200」宣告的值，一律是文字；使用者可以在卡片上改
      def param(key, default = nil)
        v = (@params || {})[key.to_s]
        v = default if v.nil?
        stop!("沒有宣告參數「#{key}」") if v.nil?
        u(v)
      end

      # 用〔ModraUp 狀態〕附的 ID 找回物件，選取已取消也找得到
      def find_pid(id)
        Sketchup.active_model.find_entity_by_persistent_id(Integer(id)) || stop!("找不到 ID #{id} 的物件，可能已被刪除或重建")
      end

      # MK.guard! 不寫參數時的檔名開頭，在 modraup/設定.json 的「模型檔名開頭」；沒設就不限定
      def prefix
        u(Settings['模型檔名開頭'])
      end

      # 執行前檢查；通過時回傳模型。prefix：模型檔名開頭，例如 MK.guard!('電氣_v1')
      def guard!(prefix = self.prefix)
        m = Sketchup.active_model
        stop!('沒有開啟模型') unless m
        stop!('請先按 Esc 回到最外層再執行') if m.active_path && !m.active_path.empty?
        file = File.basename(u(m.path))
        stop!("模型檔名應以 #{prefix} 開頭（目前：#{file.empty? ? '尚未存檔' : file}）") unless file.start_with?(prefix)
        m
      end

      # ---- 樓層 ----

      def root_groups
        Sketchup.active_model.entities.to_a.select { |e| inst?(e) && layer(e) != '原始模型' && !layer(e).start_with?('重複_') }
      end

      # 根層樓層群組，不是剛好 1 個就停止
      def floor(fname)
        hit = root_groups.select { |e| name(e) == fname }
        stop!("根層 #{fname} 應為 1 個，找到 #{hit.size} 個") unless hit.size == 1
        hit[0]
      end

      # 全部樓層，由下往上
      def floors
        root_groups.select { |e| name(e) =~ FLOOR }.sort_by do |e|
          n = name(e)
          case n
          when 'FS' then [0, 0, n]
          when /\AB(\d+)F/ then [1, -$1.to_i, n]
          when 'GL' then [2, 0, n]
          when /\A(\d+)FL/ then [3, $1.to_i, n]
          else [4, n == 'RF' ? 99 : n[/\d+/].to_i, n]
          end
        end
      end

      # 依序走樓層，交出 (樓層, [{ :defn, :t, :scale, :shared }])。每個定義整次只出現一次；
      # 略過名稱開頭「管」與 MEP／.rvt。shared：自己或上層被多處共用，改了別處也會變
      def each_def(list, depth = 4)
        seen = {}
        list.each do |fl|
          defs = []
          walk = lambda do |d, t, level, shared|
            next if seen[d]
            seen[d] = true
            shared ||= level > 1 && d.respond_to?(:instances) && d.instances.size > 1
            defs << { :defn => d, :t => t, :scale => scale(t), :shared => shared }
            next if level >= depth
            d.entities.to_a.each do |e|
              next unless inst?(e)
              n = name(e)
              next if n.start_with?('管') || n =~ /MEP|\.rvt/i
              walk.call(e.definition, t * e.transformation, level + 1, shared)
            end
          end
          walk.call(fl.definition, fl.transformation, 1, false)
          yield fl, defs
        end
        nil
      end

      # ---- 修改模型的外框 ----

      # 一步操作：正常結束就提交，任何例外都取消。區塊內用 raise '原因' 表示核對不符
      def op(title)
        raise ArgumentError, 'MK.op 不能放在另一個 MK.op 或 MK.dry 裡' if @in_op
        early!
        m = Sketchup.active_model
        done = @trial
        warm
        @in_op = true
        m.start_operation(title, true) unless @trial
        begin
          r = yield
          if @trial
            @planned += 1
            return r
          end
          Undo.write(m, @run_id, @commits.to_i + 1)
          m.commit_operation
          done = true
          @commits = @commits.to_i + 1
          r
        rescue RuntimeError => e
          raise Stop, reason(e)
        ensure
          @in_op = false
          m.abort_operation unless done
        end
      end

      # 試算時估的正式執行步數；ModraUp 只能復原最近 100 步
      attr_reader :planned

      # 批次用：失敗只取消這一步並回傳原因，成功回傳 nil，不中斷後面的項目
      def try_op(title, &blk)
        op(title, &blk)
        nil
      rescue StandardError => e
        e.is_a?(Stop) ? u(e.message) : plain(e)
      end

      # ---- 散面分類 ----

      # 第一層散面依相連分組：[{ :faces, :n, :lo, :hi, :size }]，座標與尺寸為 m（已乘群組 transformation）
      def loose_groups(inst)
        t = inst.transformation
        fs = faces(inst.definition.entities)
        connected(fs).map do |ids|
          pts = ids.flat_map { |i| fs[i].vertices.map { |v| q = v.position.transform(t); [q.x.to_f * 0.0254, q.y.to_f * 0.0254, q.z.to_f * 0.0254] } }
          lo, hi = [:min, :max].map { |k| (0..2).map { |a| pts.map { |p| p[a] }.send(k) } }
          { :faces => ids.map { |i| fs[i] }, :n => ids.size, :lo => lo, :hi => hi, :size => (0..2).map { |a| hi[a] - lo[a] } }
        end
      end

      # 依尺寸（m）分類
      def classify(size)
        dx, dy, dz = size
        long, short = [dx, dy].max, [dx, dy].min
        if dz >= 1.5 && long <= 1.5 then '柱'
        elsif dz <= 0.8 && short >= 1.0 then '樓板'
        elsif dz <= 1.2 && short <= 1.0 && long >= 1.5 then '梁'
        elsif dz >= 1.0 && short <= 0.8 && long >= 1.5 then '牆'
        else '其他'
        end
      end

      # 唯讀：這層有哪些結構方塊可以包群組。:key 供執行時核對數量
      def pack_plan(fl, opt = {})
        o = BLOCK.merge(opt)
        all = loose_groups(fl)
        list = all.select { |g| g[:n] <= o[:max_faces] && g[:size].max >= o[:min_big] && g[:size].min >= o[:min_thin] }
        list.each { |g| g[:kind] = classify(g[:size]) }
        count = Hash.new(0)
        list.each { |g| count[g[:kind]] += 1 }
        total = all.inject(0) { |s, g| s + g[:n] }
        moved = list.inject(0) { |s, g| s + g[:n] }
        { :floor => name(fl), :list => list, :total => total, :moved => moved, :count => count, :key => [total, moved, count.sort] }
      end

      def pack_text(plan)
        kinds = (KINDS + ['其他']).select { |k| plan[:count][k] > 0 }.map { |k| "#{k == '其他' ? '未分類' : k} #{plan[:count][k]}" }
        "#{plan[:list].size} 組、#{plan[:moved]} 片#{kinds.empty? ? '' : "（#{kinds.join('、')}）"}；散面 #{plan[:total]} → #{plan[:total] - plan[:moved]}"
      end

      # 會修改模型：結構方塊各包成群組並套「樓層_類別」標記，一層一步，數量或面積不符就取消。expect 給 pack_plan 的 :key
      def pack_blocks(fl, opt = {}, expect = nil)
        plan = pack_plan(fl, opt)
        fname = plan[:floor]
        stop!("#{fname}：數量和試算不同，沒有修改") if expect && expect != plan[:key]
        return plan if plan[:list].empty?
        m = Sketchup.active_model
        tag = {}
        KINDS.each { |k| tag[k] = m.layers["#{fname}_#{k}"] }
        lack = KINDS.reject { |k| tag[k] }
        stop!("#{fname}：找不到標記 #{lack.map { |k| "#{fname}_#{k}" }.join('、')}") unless lack.empty?
        ents = fl.definition.entities
        groups0 = ents.to_a.select { |e| inst?(e) }
        # 編號接在同名群組的最大號之後，重跑不會重名
        seq = Hash.new(0)
        groups0.each { |g| seq[$1] = [seq[$1], $2.to_i].max if u(g.name) =~ /\A#{Regexp.escape(fname)}_(.+)_(\d+)\z/ }
        dup = plan[:list].map { |g| duplicates(g[:faces]) }
        dup_n = dup.inject(0) { |s, d| s + d.size }
        stop!("#{fname}：重複面 #{dup_n} 片，超過 20 片，沒有修改") if dup_n > 20
        op("#{fname} 結構方塊包群組") do
          order = plan[:list].each_with_index.sort_by { |g, _| [g[:kind], ((g[:lo][0] + g[:hi][0]) * 5).round, ((g[:lo][1] + g[:hi][1]) * 5).round] }
          made = order.map do |g, i|
            kind = g[:kind] == '其他' ? '未分類' : g[:kind]
            # 完全重疊的重複面會被 ModraUp 併成一片，預期值先扣掉
            want_n = g[:n] - dup[i].size
            want_a = area(g[:faces]) - area(dup[i])
            box = ents.add_group(g[:faces] + g[:faces].flat_map(&:edges).uniq)
            raise "#{kind} 包群組失敗" unless box
            box.name = format('%s_%s_%02d', fname, kind, seq[kind] += 1)
            box.layer = tag[kind] if tag[kind]
            [box, want_n, want_a]
          end
          # 全部包完再核對：後面的 add_group 可能影響前面的群組
          made.each do |box, want_n, want_a|
            raise '有群組在過程中失效' unless box.valid?
            fs = faces(box.definition.entities)
            raise "#{u(box.name)} 面數 #{fs.size}，應為 #{want_n}" unless fs.size == want_n
            raise "#{u(box.name)} 面積不符" unless (area(fs) - want_a).abs <= want_a * 1e-6 + 1e-3
          end
          left = faces(ents).size
          raise "散面剩 #{left} 片，應為 #{plan[:total] - plan[:moved]}" unless left == plan[:total] - plan[:moved]
          now = ents.to_a.count { |e| inst?(e) }
          raise "群組數 #{groups0.size} → #{now}，應多 #{made.size}" unless now == groups0.size + made.size
        end
        plan.merge(:dup => dup_n)
      end

      # 頂點完全相同的重複面（每組保留一片，回傳其餘）
      def duplicates(list)
        seen = {}
        list.select do |f|
          k = f.loops.map { |lp| lp.vertices.map { |v| p = v.position; [p.x, p.y, p.z].map { |c| (c.to_f * 1000).round } }.sort }.sort
          seen[k] ? true : (seen[k] = true) && false
        end
      end

      # ---- 三角形併四邊形 ----

      # 唯讀：可以併成凸四邊形的三角形配對，回傳中間的斜邊。法線、共平面 0.5 mm、材質與圖層都要相同
      def tri_pairs(defn, scale = 1.0)
        k = scale * 25.4
        used = {}
        cut = []
        faces(defn.entities).each do |a|
          next if used[a] || a.vertices.size != 3
          a.edges.each do |e|
            next unless e.faces.size == 2
            b = (e.faces - [a])[0]
            next unless b && !used[b] && b.vertices.size == 3 && pair?(a, b, e, k)
            used[a] = used[b] = true
            cut << e
            break
          end
        end
        cut
      end

      # 會修改模型：一個定義一步操作，逐對刪斜邊並確認長出面積相符的面，被丟掉的照原座標補回；不符就取消這個定義
      # 回傳 { :pairs, :merged, :patched, :skipped, :extra, :error }，error 為 nil 表示成功
      # expect 給試算的對數，不同就不改
      def merge_tris(defn, scale = 1.0, title = '三角面併四邊形', expect = nil)
        cut = tri_pairs(defn, scale)
        r = { :pairs => cut.size, :merged => 0, :patched => 0, :skipped => 0, :extra => 0, :error => nil }
        return r.merge(:error => "可併 #{cut.size} 對，和試算的 #{expect} 對不同") if expect && expect != cut.size
        return r if cut.empty?
        ents = defn.entities
        before = faces(ents)
        n0 = before.size
        a0 = area(before)
        r[:error] = try_op(title) do
          cut.each { |e| r[merge_pair(ents, e)] += 1 }
          now = faces(ents)
          a1 = area(now)
          raise "面積變動 #{((a1 - a0) / a0 * 100).round(4)}%（面數 #{n0} → #{now.size}）" unless (a1 - a0).abs <= a0 * 1e-6 + 1e-6
          r[:extra] = now.size - (n0 - r[:merged])
          raise "面數 #{n0} → #{now.size}，應少 #{r[:merged]}（略過 #{r[:skipped]} 對）" unless r[:extra].between?(0, 2)
        end
        r
      end

      # ---- 圓管 ----

      # 唯讀：一組面是不是單純直圓管。是就回傳 { :mm => [外徑, 長度], ... }，否則 :box（方形或平面）或 :run（彎頭、管串等）
      def fit_pipe(list, scale = 1.0)
        c = Pipes.new(nil, [], scale).fit(list.map { |f| Pipes.polygon(f) })
        c.is_a?(Hash) ? c.merge(:mm => [c[:r] * 2, c[:len]].map { |v| (v * scale * 25.4).round(1) }) : c
      end

      # 唯讀：這層有哪些管子可以整理。colors 給 Pipes::CONFIRMED（預設）或 Pipes::ALL
      def pipe_plan(fl, colors = Pipes::CONFIRMED)
        Pipes.new(fl, colors).plan
      end

      # 會修改模型：直管重畫成圓柱（核對尺寸位置後刪除原面），其他管子只包群組與隱藏線條；一層一步，不符就取消
      def clean_pipes(fl, colors = Pipes::CONFIRMED, limit_sec = 240, expect = nil)
        Pipes.new(fl, colors).clean(limit_sec, expect)
      end

      private

      def step_name(x)
        n = if x.is_a?(Hash) then u(x[:name])
            elsif inst?(x) then name(x)
            else x.is_a?(String) || x.is_a?(Symbol) ? u(x) : ''
            end
        n[0, 60]
      end

      def xyz(p)
        [p.x.to_f, p.y.to_f, p.z.to_f]
      end

      def pair?(a, b, e, k)
        na = a.normal
        nb = b.normal
        return false unless na.x * nb.x + na.y * nb.y + na.z * nb.z > 0.99999
        return false unless a.material == b.material && a.back_material == b.back_material && a.layer == b.layer
        q = (b.vertices - a.vertices)[0]
        r = (a.vertices - e.vertices)[0]
        return false unless q && r && (a.vertices | b.vertices).size == 4
        n = xyz(na)
        q, r, v1, v2 = [q, r, *e.vertices].map { |v| xyz(v.position) }
        dot = lambda { |s, t| s[0] * t[0] + s[1] * t[1] + s[2] * t[2] }
        sub = lambda { |s, t| [s[0] - t[0], s[1] - t[1], s[2] - t[2]] }
        cross = lambda { |s, t| [s[1] * t[2] - s[2] * t[1], s[2] * t[0] - s[0] * t[2], s[0] * t[1] - s[1] * t[0]] }
        return false unless (dot.call(n, sub.call(q, r)) * k).abs < 0.5
        d2 = sub.call(v2, v1)
        cx = cross.call(sub.call(q, r), d2)
        sum = a.area + b.area
        return false unless (Math.sqrt(dot.call(cx, cx)) / 2 - sum).abs <= sum * 1e-6 + 1e-9
        side = lambda { |p| dot.call(cross.call(d2, sub.call(p, v1)), n) }
        side.call(r) * side.call(q) < 0
      end

      # 刪一條斜邊；回傳 :merged、:patched（被丟掉後補回）或 :skipped，其他情況 raise
      def merge_pair(ents, e)
        return :skipped unless e.valid? && e.faces.size == 2
        fa, fb = e.faces
        sum = fa.area + fb.area
        ends = e.vertices
        tips = [(fa.vertices - ends)[0], (fb.vertices - ends)[0]]
        old = [fa, fb].map { |f| [f.outer_loop.vertices.map(&:position), f.material, f.back_material, f.normal, f.layer] }
        base = ents.length
        ents.erase_entities(e)
        drop = base - ents.length
        common = ends.all?(&:valid?) ? ends[0].faces & ends[1].faces : []
        # ModraUp 可能重建斜邊端點，改用另外兩角找新面
        common = tips[0].faces & tips[1].faces if common.empty? && tips.all? { |v| v && v.valid? }
        hit = common.find { |f| f.vertices.size >= 4 && (f.area - sum).abs <= sum * 1e-6 + 1e-6 }
        return :skipped if drop.zero? && e.valid?
        return :merged if hit && [2, 3].include?(drop)
        unless drop == 3 && common.empty?
          where = old.flat_map(&:first).map { |p| xyz(p).map { |v| (v * 25.4).round } }.uniq.map { |p| p.join(',') }.join(' ')
          raise "刪邊後物件少 #{drop}、共用面 #{common.size} 片（#{common.map { |f| "#{f.vertices.size} 點 #{(f.area * 645.16).round}" }.join('、')} mm²；原兩片 #{(sum * 645.16).round} mm²）｜定義座標 mm #{where}"
        end
        old.each do |pts, mat, back, nrm, lay|
          f = ents.add_face(pts)
          raise '補回三角形失敗' unless f
          f.reverse! if f.normal % nrm < 0
          f.material = mat if mat
          f.back_material = back if back
          f.layer = lay if lay
        end
        :patched
      end
    end
  end
end
