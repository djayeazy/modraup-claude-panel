# 共用函式庫的幾何部分：試算、收集面、開口環、重建面、依材質找物件、改圖層、讀資料檔。腳本一樣以 MK 呼叫。
require 'json'

module ScriptRunner
  module Kit
    M = 0.0254 # 英吋換公尺
    DATA_MAX = 50_000_000
    WAS = '原圖層' # set_layer 記在物件上的標記名稱（字典 MK）
    # 常見的 ModraUp 英文錯誤改成看得懂的說明
    PLAIN = [
      [/deleted (entity|object)/i, '用到已經不存在的物件：前面的步驟把它刪除、合併或重建了，要重新取得物件再處理'],
      [/duplicate points/i, '補面的點有重複，要先去掉相同的點'],
      [/not planar|aren't planar|are not coplanar/i, '補面的點不在同一個平面上'],
      [/undefined method .* for nil/i, '找不到要處理的物件（得到空值），請先確認名稱或數量']
    ].freeze

    class << self
      # 錯誤轉成白話；沒有對應的說明時回傳原文
      def plain(e)
        text = u(e.message)
        hit = PLAIN.find { |re, _| text =~ re }
        hit ? "#{hit[1]}（#{e.class}：#{text.lines.first.to_s.strip[0, 160]}）" : "#{e.class} #{text}"
      end

      # 自己 raise 的原因照原文；ModraUp 的英文錯誤轉白話
      def reason(e)
        PLAIN.any? { |re, _| u(e.message) =~ re } ? plain(e) : u(e.message)
      end

      # 試算：區塊內可以暫時改模型，結束後一律取消，回傳區塊的結果。
      # 區塊裡新增的物件取消後就不存在，只能帶出數字和文字
      def dry(title = '試算')
        raise ArgumentError, 'MK.dry 不能放在 MK.op 裡' if @in_op
        raise ArgumentError, '開頭寫了「# 模式：試算」的腳本會自動試算，不要再用 MK.dry' if @trial
        early!
        m = Sketchup.active_model
        warm
        @in_op = @dry = true
        m.start_operation(title, true)
        begin
          yield
        rescue RuntimeError => e
          raise Stop, reason(e)
        ensure
          @in_op = @dry = false
          m.abort_operation
        end
      end

      # 插入點在原點、縮放 1、不旋轉。直接比對數值，因為 pt.distance(ORIGIN) 在 ModraUp 不可靠
      def at_origin?(t)
        a = t.to_a.map(&:to_f)
        a.each_with_index.all? { |v, i| i == 15 || (v - ([0, 5, 10].include?(i) ? 1 : 0)).abs < (i > 11 ? 1e-3 : 1e-6) } && (a[15] - 1).abs < 1e-6
      end

      # 只讀 modraup/data/<名稱>.json，印出版本；不能讀其他位置，也不寫檔
      def data(name)
        base = u(name).sub(/\.json\z/, '')
        stop!("資料名稱「#{base}」不能含路徑") if base.empty? || base =~ %r{[/\\]|\A\.}
        path = File.join(BASE, 'data', "#{base}.json")
        stop!("找不到 data/#{base}.json") unless File.file?(path) && !File.symlink?(path) && !File.symlink?(File.dirname(path))
        stop!("data/#{base}.json 超過 50 MB") if File.size(path) > DATA_MAX
        d = JSON.parse(File.read(path, :mode => 'r:BOM|UTF-8'))
        ver = d.is_a?(Hash) ? (d['version'] || d['版本']) : nil
        say "資料：data/#{base}.json（版本 #{ver || '未註明'}，檔案時間 #{File.mtime(path).strftime('%Y-%m-%d %H:%M')}）"
        d
      rescue JSON::ParserError
        stop!("data/#{base}.json 不是正確的 JSON")
      end

      # 唯讀：root 往下 depth 層的面，座標換算成實際位置（m）。略過「原始模型」「重複_」與隱藏的圖層；
      # root 自己的圖層關閉時，同圖層的內容照樣收。有略過隱藏圖層就印一行說明
      # 每筆 { :f, :inst 所在群組, :t, :area, :normal, :loops, :lo, :hi, :path }；有給區塊時只留區塊回傳真的
      def world_faces(root, depth = 4, hidden = false)
        out = []
        shut = Hash.new { |h, k| h[k] = [0, 0] }
        walk = lambda do |own, t, level, path|
          ents = own.definition.entities
          k2 = (scale(t) * M)**2
          ents.to_a.each do |e|
            next if skip_layer?(e, true)
            if !hidden && closed?(e) && e.layer != root.layer
              face?(e) ? shut[layer(e)][0] += 1 : inst?(e) && shut[layer(e)][1] += 1
              next
            end
            if face?(e)
              loops = e.loops.map { |lp| lp.vertices.map { |v| meter(v.position, t) } }
              lo, hi = [:min, :max].map { |k| (0..2).map { |a| loops[0].map { |p| p[a] }.send(k) } }
              x = { :f => e, :inst => own, :t => t, :area => e.area * k2, :normal => turn(e.normal, t), :loops => loops, :lo => lo, :hi => hi, :path => path }
              out << x if !block_given? || yield(x)
            elsif inst?(e) && level < depth
              walk.call(e, t * e.transformation, level + 1, path + [name(e)])
            end
          end
        end
        walk.call(root, root.transformation, 1, [name(root)])
        tell_shut(name(root), shut)
        out
      end

      # 唯讀：疊在同一平面、朝同一方向的面有幾對（破圖的來源）。lo、hi 給範圍（公尺，只看 X、Y），不給就查整個 root。
      # 朝反方向的多半是兩個實體貼合，不算。只算面內真的重疊的，邊碰邊、只有外框重疊都不算。
      # 修改前後各量一次，變多就在 MK.op 裡 raise。opt：:tol 同平面容許 m、:min 外框重疊至少 m²、:skip 略過的圖層
      def overlap_count(root, lo = nil, hi = nil, opt = {})
        o = { :tol => 0.003, :min => 0.01, :skip => /原圖|待刪除|停用|暫藏/ }.merge(opt)
        list = world_faces(root) do |x|
          x[:area] >= o[:min] && x[:path].drop(1).none? { |n| n =~ o[:skip] } && layer(x[:f]) !~ o[:skip] &&
            (lo.nil? || (0..1).all? { |i| x[:hi][i] >= lo[i] - 0.5 && x[:lo][i] <= hi[i] + 0.5 })
        end
        list.each_with_index { |x, i| x[:i] = i }
        ix = rect_index(list)
        list.sum { |a| ix.near(a[:lo], a[:hi], 0.001).count { |b| b[:i] > a[:i] && stacked?(a, b, o) } }
      end

      # 唯讀：一組面的開口邊，切開 T 形接點後串成封閉環。t 為這些面所在群組的 transformation，tol 為 mm
      # :loops 每筆 { :pts 群組內座標的點, :world 公尺, :area m², :normal, :flat 是否同一平面, :level 是否水平, :z }
      # :open 串不起來的段 [{ :world, :len }]。整片面的外緣也是開口邊，要不要補由呼叫的人判斷
      def border_loops(list, t = Geom::Transformation.new, tol = 1.5)
        inside = {}
        list.each { |f| inside[f] = true }
        pos = {}
        loc = {}
        key = lambda do |p|
          a = meter(p, t)
          k = a.map { |v| (v * 1000).round }
          pos[k] ||= a
          loc[k] ||= p
          k
        end
        segs = list.flat_map(&:edges).uniq.select { |e| e.faces.count { |o| inside[o] } == 1 }
                   .map { |e| e.vertices.map { |v| key.call(v.position) } }.reject { |a, b| a == b }
        chains = walk_loops(split(segs, pos, tol / 1000.0), pos)
        loops = chains[:closed].map do |ks|
          pts = ks.map { |k| pos[k] }
          n = newell(pts)
          size = Math.sqrt(dot(n, n))
          next if size < 1e-6
          n = n.map { |v| v / size }
          off = pts.map { |p| dot(n, minus(p, pts[0])).abs }.max
          { :pts => ks.map { |k| loc[k] }, :world => pts, :area => size / 2, :normal => n, :flat => off <= [tol, 2.0].max / 1000, :level => n[2].abs > 0.999, :z => pts[0][2] }
        end
        open = chains[:open].map { |ks| w = ks.map { |k| pos[k] }; { :world => w, :len => w.each_cons(2).inject(0.0) { |s, (a, b)| s + Math.sqrt(dot(minus(b, a), minus(b, a))) } } }
        { :loops => loops.compact, :open => open }
      end

      # 會修改模型，要放在 MK.op 或 MK.dry 裡：把面照原座標補到 group，原面不動、不刪除。
      # 先全部補面，再翻面與設材質圖層（邊補邊翻會影響同平面重疊面的合併）。兩邊要在同一層座標。
      # 回傳 { :made 片數, :area, :source 來源面積, :dup 完全重複的面積, :overlap 同平面重疊併掉的面積, :failed 無法成面的面, :loose 對不到來源的片數 }，面積為 m²
      def rebuild(list, group, t = Geom::Transformation.new)
        raise ArgumentError, 'MK.rebuild 要放在 MK.op 或 MK.dry 裡' unless @in_op
        ge = group.definition.entities
        raise 'MK.rebuild 的目標群組要是空的' unless faces(ge).empty?
        k2 = (scale(t) * M)**2
        dup = {}
        duplicates(list).each { |f| dup[f] = true }
        src = list.reject { |f| dup[f] }.map do |f|
          { :f => f, :loops => f.loops.map { |lp| clean_points(lp.vertices.map(&:position)) }, :n => xyz(f.normal), :area => f.area, :mat => f.material, :back => f.back_material, :layer => f.layer }
        end
        outer = {}
        src.each { |d| outer[point_key(d[:loops][0])] = true }
        failed = src.reject { |d| add_with_holes(ge, d[:loops], outer) }
        ok = src - failed
        loose = faces(ge).count { |f| !dress(f, ok) }
        total = area(list) * k2
        twice = area(dup.keys) * k2
        got = area(faces(ge)) * k2
        lost = failed.inject(0.0) { |s, d| s + d[:area] } * k2
        { :made => faces(ge).size, :area => got, :source => total, :dup => twice, :overlap => total - twice - lost - got, :failed => failed.map { |d| d[:f] }, :loose => loose }
      end

      def rebuild_text(r)
        "重建 #{r[:made]} 片、#{r[:area].round(2)} m²（來源 #{r[:source].round(2)}，完全重複 #{r[:dup].round(2)}，重疊併掉 #{r[:overlap].round(2)} m²）；無法成面 #{r[:failed].size} 片、對不到來源 #{r[:loose]} 片"
      end

      # 唯讀：第一層用到這個材質的物件。name 可寫 '0,204,204' 或完整材質名稱
      # 群組：本身是這個材質，或裡面第一層的面全部都是。edges 只列沒有接面的邊
      def by_material(insts, name)
        want = name =~ /\A\d+,\s*\d+,\s*\d+\z/ ? "CAD RGB #{name.delete(' ')}" : name
        hit = lambda { |x| !x.nil? && u(x.respond_to?(:display_name) ? x.display_name : x.name) == want }
        out = { :faces => [], :edges => [], :groups => [] }
        (insts.is_a?(Array) ? insts : [insts]).each do |i|
          i.definition.entities.to_a.each do |e|
            if face?(e) then out[:faces] << e if hit.call(e.material)
            elsif edge?(e) then out[:edges] << e if e.faces.empty? && hit.call(e.material)
            elsif inst?(e)
              fs = faces(e.definition.entities)
              out[:groups] << e if hit.call(e.material) || (fs.any? && fs.all? { |f| hit.call(f.material) })
            end
          end
        end
        out
      end

      # 會修改模型，要放在 MK.op 或 MK.dry 裡：把物件移到圖層（沒有就新增），hide 為真時關閉該圖層。面的邊一起移。
      # 每個物件會記住原本的圖層，之後可用 restore_layer 移回。folder：放進哪個圖層資料夾，子資料夾也會找，沒有才在最外層新增；
      # 同名超過一個就停止（試算時也會檢查，但不新增、不移動）。回傳改到的物件數
      def set_layer(list, name, hide = false, folder: nil)
        raise ArgumentError, 'MK.set_layer 要放在 MK.op 或 MK.dry 裡' unless @in_op
        list = [list].flatten # 單一物件也收
        m = Sketchup.active_model
        fd = folder && find_folder(folder)
        lay = m.layers[name] || m.layers.add(name)
        raise "「#{name}」是目前使用中的圖層，不能關閉" if hide && m.respond_to?(:active_layer) && m.active_layer == lay
        all = (list + list.select { |e| face?(e) }.flat_map(&:edges)).uniq
        n = all.count { |e| e.layer != lay && (e.set_attribute('MK', WAS, layer(e)); e.layer = lay) }
        bad = all.count { |e| e.layer != lay }
        raise "圖層「#{name}」有 #{bad} 個物件沒有改到" if bad > 0
        put_in_folder(lay, folder, fd) if folder && !@trial && !@dry
        lay.visible = false if hide
        n
      end

      # 會修改模型，要放在 MK.op 或 MK.dry 裡：依 set_layer 記下的原圖層移回，面的邊一起移。
      # 任何一個原圖層已經不存在就停止，全部不動。回傳移回的物件數（不開關圖層）
      def restore_layer(list)
        raise ArgumentError, 'MK.restore_layer 要放在 MK.op 或 MK.dry 裡' unless @in_op
        list = [list].flatten
        all = (list + list.select { |e| face?(e) }.flat_map(&:edges)).uniq
        was = lambda { |e| u(e.get_attribute('MK', WAS)) }
        have = all.reject { |e| was.call(e).empty? }
        raise '這些物件都沒有原圖層的紀錄' if have.empty?
        lays = Sketchup.active_model.layers.to_a.map { |l| [u(l.name), l] }.to_h
        lost = have.map { |e| was.call(e) }.uniq.reject { |n| lays[n] }
        raise "原圖層「#{lost.first(5).join('」「')}」已經不存在，沒有移回" if lost.any?
        none = list.count { |e| was.call(e).empty? }
        say "有 #{none} 個物件沒有原圖層的紀錄，留在原處" if none > 0
        have.each do |e|
          to = lays[was.call(e)]
          e.layer = to
          raise "有物件沒有移回「#{u(to.name)}」" unless e.layer == to
          e.set_attribute('MK', WAS, '')
        end
        have.size
      end

      # 唯讀：一層 entities 裡的虛線（隱藏邊、柔化邊）分類。scale 為這層的縮放（MK.scale(群組.transformation)）
      # 兩側同平面（tol mm）、同材質與圖層的才可刪；兩側面最細處小於 thin mm 的歸「細長」
      # 回傳 { :count => 分類計數, :normal => [pid], :slim => [pid] }
      def hidden_plan(ents, scale = 1.0, opt = {})
        o = { :tol => 0.5, :thin => 2.0 }.merge(opt)
        k = scale * 25.4
        tol = o[:tol] / k
        count = Hash.new(0)
        plan = { :count => count, :normal => [], :slim => [], :edges => {} }
        ents.to_a.grep(Sketchup::Edge).each do |e|
          next unless e.hidden? || e.soft?
          fs = e.faces
          flat = fs.size == 2 && fs[0].normal % fs[1].normal > 0.99999 && coplanar?(fs[0], fs[1], tol)
          ok = flat && fs[0].material == fs[1].material && fs[0].back_material == fs[1].back_material && fs[0].layer == fs[1].layer
          count[ok ? '可刪' : (fs.size != 2 ? "接 #{fs.size} 面" : (flat ? '材質或圖層不同' : '曲面'))] += 1
          next unless ok
          pid = e.persistent_id
          plan[fs.any? { |f| thinnest(f) * k < o[:thin] } ? :slim : :normal] << pid
          plan[:edges][pid] = e
        end
        plan
      end

      # 會修改模型：刪 hidden_plan 找到的虛線，兩片合成一片。自己分步提交，不要包 MK.op。
      # 一般邊每 per 條一步、附近面積要不變（1 mm²）；細長面每 per/10 條一步、每條最多少 loose cm²。
      # ModraUp 把兩片都丟掉時照合併後外框自己補一片；不符的那步取消、對半找出問題邊跳過；一般不過的改用細長規則再試。
      # 「# 模式：試算」的試算那次只回傳分類，不刪。結果 { :plan, :count, :skipped => [原因], :area => [前, 後] m², :lost => cm², :sec => 刪邊秒數 }
      # 給區塊就分段執行（可看進度、可停止），全部做完後把結果交給區塊；不給區塊就一次做完並回傳結果，中途不能停。
      # 後面積由各步核對過的差額累計。提交後不可再列出整層：ModraUp 會逐一搜尋 ID，大樓層要 30 分鐘以上
      def merge_hidden(ents, scale = 1.0, opt = {}, &blk)
        raise ArgumentError, 'MK.merge_hidden 自己分步提交，不要放在 MK.op 或 MK.dry 裡' if @in_op
        raise ScriptError, 'MK.merge_hidden 有區塊時要寫在最外層，不能放在 MK.each_step 的某一段裡' if blk && !@body
        o = { :per => 100, :loose => 1.0 }.merge(opt)
        all = ents.to_a
        plan = hidden_plan(all, scale, o)
        r = { :plan => plan, :count => Hash.new(0), :skipped => [], :area => nil, :lost => 0.0, :sec => 0.0 }
        if @trial
          # 失敗的步驟會對半再試，實際步數約為批數的兩倍（實測：56 批做了 106 步）
          @planned += 2 * ((plan[:normal].size / o[:per].to_f).ceil + (plan[:slim].size / [o[:per] / 10, 1].max.to_f).ceil)
          blk.call(r) if blk
          return r
        end
        k2 = (scale * M)**2
        a0 = area(faces(all)) * k2
        limit = { '一般' => 1e-6 / k2, '細長' => o[:loose] / 1e4 / k2 }
        thin = [o[:per] / 10, 1].max
        again = []
        cut = lambda { |ids, n, tag| ids.each_slice(n).map { |x| { :name => "刪虛線 #{tag}", :ids => x, :tag => tag } } }
        work = lambda do |x|
          t = Time.now
          hidden_batch(ents, x[:ids], x[:tag], limit, k2, r, again)
          r[:sec] += Time.now - t
        end
        done = lambda do
          r[:area] = [a0, a0 + r[:lost] / 1e4]
          r
        end
        jobs = cut.call(plan[:normal], o[:per], '一般') + cut.call(plan[:slim], thin, '細長')
        unless blk
          jobs.each(&work)
          cut.call(again, thin, '細長').each(&work)
          return done.call
        end
        each_step(jobs, &work)
        each_step([{ :name => '刪虛線 結果' }]) do |x|
          # 一般規則不過的邊到這裡才知道有哪些，改用細長規則再做，做完再印結果
          rest = cut.call(again, thin, '細長')
          insert([x]) { blk.call(done.call) }
          insert(rest, &work)
        end
      end

      def hidden_text(r)
        p = r[:plan]
        s = "虛線：#{p[:count].map { |x, v| "#{x} #{v}" }.join('、')}｜可刪中 一般 #{p[:normal].size}、細長 #{p[:slim].size}"
        return s + '（試算只分類，正式執行才刪）' unless r[:area]
        s + "\n結果：#{r[:count].map { |x, v| "#{x} #{v}" }.join('、')}｜跳過 #{r[:skipped].size} 條（已還原）｜刪邊 #{r[:sec].round(1)} 秒\n" \
            "面積 #{r[:area][0].round(4)} → #{r[:area][1].round(4)} m²（每步核對附近面積，差額累計 #{r[:lost].round(1)} cm²）"
      end

      private

      # 刪一批虛線，一步操作。不符就取消並對半找出問題邊；一般規則單條不過的放進 again，改用細長規則
      def hidden_batch(ents, ids, tag, limit, k2, r, again)
        c = Hash.new(0)
        sum = 0.0
        err = try_op("刪虛線 #{tag} #{ids.size} 條") do
          ids.each do |pid|
            # 取消過的步驟會讓原本的邊失效，才用 ID 找回
            e = r[:plan][:edges][pid]
            e = r[:plan][:edges][pid] = Sketchup.active_model.find_entity_by_persistent_id(pid) unless e && e.valid?
            next c['已不存在'] += 1 unless e && e.valid? && e.faces.size == 2
            sum += merge_edge(ents, e, c, limit[tag], k2)
          end
        end
        if err.nil?
          c.each { |x, v| r[:count]["#{tag}#{x}"] += v }
          r[:lost] += sum * k2 * 1e4
        elsif ids.size > 1
          ids.each_slice((ids.size + 1) / 2) { |x| hidden_batch(ents, x, tag, limit, k2, r, again) }
        elsif tag == '一般'
          again << ids[0]
          r[:count]['一般不過改細長'] += 1
        else
          r[:skipped] << err
        end
      end

      # 各層的圖層資料夾 [[資料夾, 路徑]]；layers.folders 只有最外層
      def layer_folders(host, path = '')
        host.folders.to_a.flat_map { |f| [[f, path + u(f.name)]] + layer_folders(f, "#{path}#{u(f.name)}／") }
      end

      # 依名稱找資料夾，子資料夾也找；沒有回傳 nil，同名超過一個就停止，不自己挑
      def find_folder(name)
        ls = Sketchup.active_model.layers
        raise '此版 ModraUp 不支援圖層資料夾' unless ls.respond_to?(:add_folder)
        hit = layer_folders(ls).select { |f, _| u(f.name) == u(name) }
        raise "圖層資料夾「#{u(name)}」有 #{hit.size} 個（#{hit.map(&:last).join('、')}），不知道要放哪一個，請先改名或合併" if hit.size > 1
        hit.empty? ? nil : hit[0][0]
      end

      def put_in_folder(lay, name, fd)
        fd ||= Sketchup.active_model.layers.add_folder(name)
        lay.folder = fd
        raise "圖層「#{u(lay.name)}」沒有放進資料夾「#{name}」" unless lay.folder == fd
      end

      def coplanar?(f, g, tol)
        pl = f.plane
        g.vertices.all? { |v| p = v.position; (pl[0] * p.x + pl[1] * p.y + pl[2] * p.z + pl[3]).abs < tol }
      end

      # 面最細處（群組內單位）：每個頂點到前後兩點連線的距離取最小
      def thinnest(f)
        vs = f.outer_loop.vertices.map(&:position)
        vs.each_index.map do |j|
          a, b, c = vs[j - 1], vs[j], vs[(j + 1) % vs.size]
          ac = c - a
          ac.length > 0 ? ((b - a) * ac).length / ac.length : 0
        end.min
      end

      # 合併後外框的一段：從 from 繞到 to，不走共用邊
      def ring_path(f, from, to)
        vs = f.outer_loop.vertices
        i = vs.index(from)
        [1, -1].map { |dir| out = []; vs.size.times { |s| v = vs[(i + dir * s) % vs.size]; out << v; break if v == to }; out }.max_by(&:size)
      end

      # 刪一條虛線；附近面積差超過 lim 就 raise（讓這一步取消），回傳面積差（群組內單位）
      def merge_edge(ents, e, c, lim, k2)
        fa, fb = e.faces
        return (c['共用不只一條邊'] += 1; 0) unless (fa.edges & fb.edges) == [e]
        vs = fa.vertices | fb.vertices
        nb = vs.flat_map(&:faces).uniq
        aloc = area(nb)
        v1, v2 = e.vertices
        pts = fa.loops.size == 1 && fb.loops.size == 1 ? (ring_path(fa, v2, v1)[0..-2] + ring_path(fb, v1, v2)[0..-2]).map(&:position) : nil
        nm = fa.normal
        src = fa
        mat, back, lay = src.material, src.back_material, src.layer
        ents.erase_entities(e)
        if !fa.valid? && !fb.valid? && pts && vs.all?(&:valid?) && (vs.flat_map(&:faces) - nb).empty?
          f = ents.add_face(pts)
          raise '兩片都被丟掉，自己補也失敗' unless f
          f.reverse! if f.normal % nm < 0
          f.material = mat if mat
          f.back_material = back if back
          f.layer = lay
          c['自己補'] += 1
        end
        now = (vs.select(&:valid?).flat_map(&:faces) + nb.select(&:valid?)).uniq
        d = area(now) - aloc
        raise "附近面積差 #{(d * k2 * 1e4).round(3)} cm²" unless d.abs <= lim
        c['合併'] += 1
        d
      end

      def skip_layer?(e, hidden)
        l = layer(e)
        l == '原始模型' || l.start_with?('重複_') || (!hidden && closed?(e))
      end

      def closed?(e)
        e.layer && e.layer.respond_to?(:visible?) && !e.layer.visible?
      end

      # 同一次執行裡，相同的說明只印一次
      def tell_shut(root, shut)
        return if shut.empty?
        n, g = shut.values.transpose.map { |a| a.inject(:+) }
        return if n + g == 0
        text = "#{root}：已略過關閉圖層的面 #{n} 片、群組 #{g} 個（圖層 #{shut.keys.first(6).join('、')}#{shut.size > 6 ? "…共 #{shut.size} 個" : ''}）；要包含請用 MK.world_faces(群組, 深度, true)"
        @told ||= {}
        say(text) unless @told[text]
        @told[text] = true
      end

      def meter(p, t)
        a = t.to_a
        x, y, z = xyz(p)
        (0..2).map { |i| (a[i] * x + a[i + 4] * y + a[i + 8] * z + a[i + 12]) * M }
      end

      # 法線轉到實際方向，長度為 1（群組縮放會改變長度）
      def turn(n, t)
        a = t.to_a
        x, y, z = xyz(n)
        v = (0..2).map { |i| a[i] * x + a[i + 4] * y + a[i + 8] * z }
        l = Math.sqrt(dot(v, v))
        l > 0 ? v.map { |c| c / l } : v
      end

      def dot(a, b)
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
      end

      def minus(a, b)
        [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
      end

      # 兩片面同平面、同方向，而且面內有重疊：在重疊範圍畫幾條掃描線，兩片在同一條線上都有的區段超過 1 mm 就是
      def stacked?(a, b, o)
        n = a[:normal]
        return false if dot(n, b[:normal]) < 0.9999 || dot(n, minus(b[:loops][0][0], a[:loops][0][0])).abs > o[:tol]
        lo, hi = (0..2).map { |i| [a[:lo][i], b[:lo][i]].max }, (0..2).map { |i| [a[:hi][i], b[:hi][i]].min }
        u, v = (0..2).sort_by { |i| n[i].abs }.first(2)
        w, h = hi[u] - lo[u], hi[v] - lo[v]
        return false if w <= 0 || h <= 0 || w * h / [n.map(&:abs).max, 0.1].max < o[:min]
        [0.031, 0.173, 0.337, 0.519, 0.683, 0.829, 0.967].any? do |k|
          p, q = [a, b].map { |x| spans(x[:loops], u, v, lo[v] + h * k) }
          p.any? { |s, e| q.any? { |s2, e2| [e, e2].min - [s, s2].max > 0.001 } }
        end
      end

      # 掃描線落在面內的區段；內環也算交點，所以洞裡不算
      def spans(loops, u, v, y)
        cut = loops.flat_map do |pts|
          pts.each_index.map do |i|
            p, q = pts[i], pts[(i + 1) % pts.size]
            p[u] + (q[u] - p[u]) * (y - p[v]) / (q[v] - p[v]) if (p[v] > y) != (q[v] > y)
          end.compact
        end
        cut.sort.each_slice(2).select { |s| s.size == 2 }
      end

      # 多邊形法線，長度為面積的兩倍；先減去第一點，避免座標很大時失準
      def newell(pts)
        n = [0.0, 0.0, 0.0]
        q = pts.map { |p| minus(p, pts[0]) }
        q.each_with_index do |a, i|
          b = q[(i + 1) % q.size]
          n[0] += a[1] * b[2] - a[2] * b[1]
          n[1] += a[2] * b[0] - a[0] * b[2]
          n[2] += a[0] * b[1] - a[1] * b[0]
        end
        n
      end

      # 線段在落於其上的點切開；切完兩邊都有的小段（T 形接點兩側）互相抵銷，只留奇數次的
      def split(segs, pos, tol)
        cell = Hash.new { |h, k| h[k] = [] }
        segs.flatten(1).uniq.each { |k| cell[pos[k].map(&:floor)] << k }
        count = Hash.new(0)
        segs.each do |a, b|
          pa = pos[a]
          d = minus(pos[b], pa)
          l2 = dot(d, d)
          near = (0..2).map { |i| (([pa[i], pos[b][i]].min - 0.01).floor..([pa[i], pos[b][i]].max + 0.01).floor).to_a }
          mids = near[0].product(near[1], near[2]).flat_map { |c| cell.fetch(c, []) }.map do |k|
            next if k == a || k == b
            s = dot(minus(pos[k], pa), d) / l2
            next unless s > 1e-6 && s < 1 - 1e-6
            e = minus(pos[k], (0..2).map { |i| pa[i] + s * d[i] })
            [s, k] if dot(e, e) < tol**2
          end
          ([a] + mids.compact.sort.map { |_, k| k } + [b]).each_cons(2) { |x, y| count[[x, y].sort] += 1 unless x == y }
        end
        count.select { |_, n| n.odd? }.keys
      end

      # 小段串成環；分岔時選最接近目前平面的方向，走回自己經過的點就先收成一個環
      def walk_loops(pieces, pos)
        adj = Hash.new { |h, k| h[k] = [] }
        pieces.each { |a, b| adj[a] << b; adj[b] << a }
        used = {}
        closed = []
        open = []
        # 先從斷頭開始，剩下的才是完整的環
        starts = adj.keys.select { |k| adj[k].size.odd? } + adj.keys
        starts.each do |s|
          while (first = adj[s].find { |w| !used[[s, w].sort] })
            path = [s]
            at = { s => 0 }
            v = first
            u0 = s
            loop do
              used[[u0, v].sort] = true
              if at[v]
                closed << path[at[v]..-1] if path.size - at[v] >= 3
                path[(at[v] + 1)..-1].each { |k| at.delete(k) }
                path = path[0..at[v]]
              else
                at[v] = path.size
                path << v
              end
              left = adj[v].reject { |w| used[[v, w].sort] }
              break if left.empty?
              u0 = v
              v = left.size > 1 ? flattest(path, left, pos) : left[0]
            end
            open << path if path.size > 1
          end
        end
        { :closed => closed, :open => open }
      end

      def flattest(path, left, pos)
        pts = path.last(12).map { |k| pos[k] }
        n = pts.size >= 3 ? newell(pts) : nil
        return left[0] unless n && dot(n, n) > 1e-12
        left.min_by { |w| d = minus(pos[w], pts[-1]); l = Math.sqrt(dot(d, d)); l > 0 ? (dot(n, d) / l).abs : 0 }
      end

      def clean_points(pts)
        pts.each_with_object([]) { |p, out| out << p unless out.any? { |o| d = minus(xyz(o), xyz(p)); dot(d, d) < 1e-6 } }
      end

      def point_key(pts)
        pts.map { |p| xyz(p).map { |v| (v * 10).round } }.sort
      end

      # 補一片面並挖內環；內環剛好是另一片面時不挖，避免把那片刪掉
      def add_with_holes(ents, loops, outer)
        return false if loops[0].size < 3
        f = begin
          ents.add_face(loops[0])
        rescue ArgumentError, RuntimeError
          nil
        end
        return false unless f
        loops[1..-1].each do |h|
          next if h.size < 3 || outer[point_key(h)]
          hole = begin
            ents.add_face(h)
          rescue ArgumentError, RuntimeError
            nil
          end
          hole.erase! if hole && hole.valid?
        end
        true
      end

      # 找同平面、範圍包住中心的來源面，照它翻面、設材質與圖層；找不到回傳 false
      def dress(f, src)
        pts = f.outer_loop.vertices.map { |v| xyz(v.position) }
        c = (0..2).map { |i| pts.map { |p| p[i] }.inject(:+) / pts.size }
        n = xyz(f.normal)
        hit = src.find do |d|
          d[:box] ||= begin
            q = d[:loops][0].map { |p| xyz(p) }
            [q[0], (0..2).map { |i| q.map { |p| p[i] }.min - 0.05 }, (0..2).map { |i| q.map { |p| p[i] }.max + 0.05 }]
          end
          p0, lo, hi = d[:box]
          (0..2).all? { |i| c[i] > lo[i] && c[i] < hi[i] } && dot(d[:n], n).abs > 0.999 && dot(d[:n], minus(c, p0)).abs < 0.05
        end
        return false unless hit
        f.reverse! if dot(n, hit[:n]) < 0
        f.material = hit[:mat] if hit[:mat]
        f.back_material = hit[:back] if hit[:back]
        f.layer = hit[:layer] if hit[:layer]
        true
      end
    end
  end
end
