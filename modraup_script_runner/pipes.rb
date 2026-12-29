# 圓管整理（v1_23 規則）：單純直管依原中心線、外徑、長度重畫成圓柱；彎頭與管串外形不變，只包群組並隱藏線條。
# 顏色只用來命名，不判定系統。不動：方形散面、外徑超過 400 mm 的圓柱、已包成元件的管件設備。
module ScriptRunner
  module Kit
    class Pipes
      SEG = 24
      MAX_D = 400
      NAMES = { '0,255,0' => '綠', '0,153,204' => '海藍', '153,0,76' => '深紫紅', '0,76,153' => '深藍', '255,127,127' => '淺紅', '255,127,191' => '粉紅',
                '127,127,255' => '淺紫藍', '255,0,0' => '紅', '204,102,178' => '紫紅', '255,255,127' => '淺黃', '255,191,0' => '橘黃',
                '0,204,204' => '青', '76,153,153' => '灰綠', '153,76,0' => '褐' }.freeze
      # 預設處理的顏色，依自己的模型修改：排水、給水、消防水
      CONFIRMED = %w[0,255,0 0,153,204 153,0,76].freeze
      ALL = NAMES.keys.freeze

      class << self
        def polygon(f)
          f.outer_loop.vertices.map { |v| xyz(v.position) }
        end

        def xyz(p)
          [p.x.to_f, p.y.to_f, p.z.to_f]
        end
      end

      def initialize(fl, colors, scale = nil)
        @fl = fl
        @colors = colors
        @k = (scale || Kit.scale(fl.transformation)) * 25.4 # 樓層內單位 → 實際 mm
      end

      # 唯讀：找出要整理的管子。:key 供執行時核對數量
      def plan
        t = Time.now
        read
        colors = Hash.new(0)
        @jobs.each { |j| colors[NAMES[j[:color]]] += 1 }
        straight, other = @jobs.partition { |j| j[:fit].is_a?(Hash) && !j[:mixed] }
        { :floor => Kit.name(@fl), :total => @faces.size, :groups => @groups.size, :straight => straight.size, :other => other.size, :moved => @jobs.inject(0) { |s, j| s + j[:ids].size },
          :colors => colors, :left => @left, :key => [@faces.size, @groups.size, @jobs.size, straight.size], :sec => Time.now - t }
      end

      # 會修改模型，一層一步。超過 limit 秒先提交已完成的部分，:todo 為剩下的件數
      def clean(limit, expect)
        items = start(expect)
        todo = 0
        t = Time.now
        Kit.op("#{@got[:floor]} 圓管整理") { todo = work(items) { Time.now - t > limit } } if items.any?
        @got.merge(:stat => @stat, :todo => todo)
      end

      # 讀取並核對數量，回傳要處理的項目；之後分批交給 work
      def start(expect = nil)
        @got = plan
        Kit.stop!("#{@got[:floor]}：數量和試算不同，沒有修改") if expect && expect != @got[:key]
        @stat = Hash.new(0)
        @ents = @fl.definition.entities
        @remain = @got[:total]
        @groups + @jobs
      end

      attr_reader :stat

      # 要放在 MK.op 裡：處理一批並核對剩餘散面，不符就 raise。區塊為真時略過其餘項目，回傳略過的件數
      def work(items)
        was = @stat.dup
        @trash = []
        todo = moved = 0
        items.each do |x|
          next todo += 1 if block_given? && yield
          next old_group(x) unless x.is_a?(Hash)
          loose(x)
          moved += x[:ids].size
        end
        @ents.erase_entities(@trash) unless @trash.empty?
        left = Kit.faces(@ents).size
        raise "剩餘散面 #{left}，應為 #{@remain - moved}" unless left == @remain - moved
        @remain = left
        todo
      rescue StandardError
        @stat = was
        raise
      end

      # 判斷是不是單純直圓管。是就回傳中心線、半徑、長度（群組內單位），否則 :box／:run
      def fit(tri)
        vec = tri.map { |ps| avec(ps) }
        dirs = []
        vec.each do |v|
          n = unit(v)
          next if n.nil? || dirs.any? { |d| dot(d, n).abs > 0.9995 }
          dirs << n
          break if dirs.size > 80
        end
        return :box if dirs.size < 4
        return :run if dirs.size > 80
        axis = nil
        dirs.first(5).combination(2) do |p, q|
          x = unit(cross(p, q))
          next unless x && dirs.all? { |d| w = dot(d, x).abs; w < 0.02 || w > 0.9995 }
          axis = x
          break
        end
        return :run unless axis
        return :box if dirs.count { |d| dot(d, axis).abs < 0.02 } < 5
        cap_v = vec.select { |v| n = unit(v); n && dot(n, axis).abs > 0.9995 }.max_by { |v| len(v) }
        return :run unless cap_v # 沒有端面
        ax = unit(cap_v)
        a1 = unit(cross(ax, ax[0].abs < 0.9 ? [1.0, 0.0, 0.0] : [0.0, 1.0, 0.0]))
        a2 = cross(ax, a1)
        pts = tri.flatten(1).uniq { |p| key(p) }
        lo, hi = pts.map { |p| dot(p, ax) }.minmax
        cap = pts.select { |p| (dot(p, ax) - lo) * @k < 0.5 }
        return :run if cap.size < 12
        c1 = cap.map { |p| dot(p, a1) }.minmax.inject(:+) / 2
        c2 = cap.map { |p| dot(p, a2) }.minmax.inject(:+) / 2
        rs = pts.map { |p| Math.hypot(dot(p, a1) - c1, dot(p, a2) - c2) }
        r = rs.max
        return :run unless rs.all? { |x| (r - x) * @k < 1.5 }
        area = vec.inject(0) { |s, v| s + len(v) }
        ideal = 2 * Math::PI * r * (hi - lo) + 2 * Math::PI * r * r
        return :run if (area / ideal - 1).abs > 0.03
        { :ax => ax, :r => r, :len => hi - lo, :base => (0..2).map { |i| ax[i] * lo + a1[i] * c1 + a2[i] * c2 } }
      end

      private

      def dot(p, q)
        p[0] * q[0] + p[1] * q[1] + p[2] * q[2]
      end

      def sub(p, q)
        [p[0] - q[0], p[1] - q[1], p[2] - q[2]]
      end

      def cross(p, q)
        [p[1] * q[2] - p[2] * q[1], p[2] * q[0] - p[0] * q[2], p[0] * q[1] - p[1] * q[0]]
      end

      def len(v)
        Math.sqrt(dot(v, v))
      end

      def unit(v)
        w = len(v)
        w < 1e-12 ? nil : [v[0] / w, v[1] / w, v[2] / w]
      end

      # 面積向量；座標很大，先減第一點
      def avec(ps)
        n = [0.0, 0.0, 0.0]
        ps.each_cons(2) { |p, q| w = cross(sub(p, ps[0]), sub(q, ps[0])); 3.times { |i| n[i] += w[i] / 2 } }
        n
      end

      # 頂點與邊以 0.2 mm 容差比對
      def key(p)
        [(p[0] * @k * 5).round, (p[1] * @k * 5).round, (p[2] * @k * 5).round]
      end

      def ekey(p, q)
        a = key(p)
        b = key(q)
        (a <=> b) <= 0 ? [a, b] : [b, a]
      end

      def edge_keys(ps)
        ps.each_index.map { |j| ekey(ps[j], ps[(j + 1) % ps.size]) }
      end

      def color(e)
        e.material ? Kit.u(e.material.name).sub('CAD RGB ', '') : '無材質'
      end

      def polygon(f, t = nil)
        t ? f.outer_loop.vertices.map { |v| Pipes.xyz(v.position.transform(t)) } : Pipes.polygon(f)
      end

      def read
        all = @fl.definition.entities.to_a
        @groups = all.select { |e| Kit.inst?(e) && old_pipe?(e) }
        # 所有顏色一起拆件：相連的面整件處理，不拆散混色的管串
        @faces = all.select { |e| Kit.face?(e) }
        @poly = @faces.map { |f| polygon(f) }
        by = Hash.new { |h, x| h[x] = [] }
        @poly.each_with_index { |ps, i| edge_keys(ps).each { |x| by[x] << i } }
        par = (0...@faces.size).to_a
        root = lambda { |x| x = par[x] = par[par[x]] while par[x] != x; x }
        by.each_value { |v| v.each { |i| par[root.call(i)] = root.call(v[0]) } }
        @jobs = []
        @left = Hash.new(0)
        (0...@faces.size).group_by { |i| root.call(i) }.each_value { |ids| sort_out(ids) }
        @need = {}
        @jobs.each { |j| j[:ids].each { |i| edge_keys(@poly[i]).each { |x| @need[x] = [] } } }
        all.each do |e|
          next unless Kit.edge?(e)
          x = @need[ekey(Pipes.xyz(e.start.position), Pipes.xyz(e.end.position))]
          x << e if x
        end
      end

      def sort_out(ids)
        count = Hash.new(0)
        ids.each { |i| count[color(@faces[i])] += 1 }
        main = count.max_by { |_, v| v }[0]
        unless @colors.include?(main)
          @left[NAMES[main] ? "其他管色 #{NAMES[main]}" : '主要是建築色、夾雜管子色'] += 1 if NAMES[main] || count.keys.any? { |x| @colors.include?(x) }
          return
        end
        c = fit(ids.map { |i| @poly[i] })
        if c == :box then @left['方形或平面'] += 1
        elsif c.is_a?(Hash) && c[:r] * 2 * @k > MAX_D then @left["外徑超過 #{MAX_D}"] += 1
        else @jobs << { :ids => ids, :color => main, :fit => c, :mixed => count.size > 1 }
        end
      end

      # 已包好但還沒整理的管子群組：名稱為 管_／管串_，或沒有名稱且全部是管子顏色
      def old_pipe?(e)
        n = Kit.u(e.name)
        named = n.start_with?('管_', '管串_')
        return false unless named || (e.is_a?(Sketchup::Group) && n.empty? && !Kit.layer(e).start_with?('重複_'))
        inner = e.definition.entities.to_a
        fs = inner.select { |x| Kit.face?(x) }
        return false if fs.empty? || inner.any? { |x| Kit.edge?(x) && x.soft? }
        return @colors.include?(color(fs[0])) if named
        inner.none? { |x| Kit.inst?(x) } && fs.all? { |x| @colors.include?(color(x)) }
      end

      def old_group(grp)
        fs = Kit.faces(grp.definition.entities)
        tri = fs.map { |f| polygon(f, grp.transformation) }
        c = fit(tri)
        title = label(c, color(fs[0]), tri)
        # 群組裡還有子群組時不重畫，避免連子群組一起換掉
        nested = grp.definition.entities.to_a.any? { |x| Kit.inst?(x) }
        box = c.is_a?(Hash) && c[:r] * 2 * @k <= MAX_D && !nested ? redraw(c, fs[0].material) : nil
        if box
          box.name = title
          box.layer = grp.layer if grp.layer
          @trash << grp
          @stat['直管重畫'] += 1
          @stat['新面數'] += SEG + 2
        else
          grp.make_unique
          grp.name = title if Kit.u(grp.name).empty?
          soften(grp)
          @stat['隱藏線條'] += 1
          @stat['新面數'] += fs.size
        end
        @stat['原面數'] += fs.size
      end

      def loose(j)
        picks = j[:ids].map { |i| @faces[i] }
        tri = j[:ids].map { |i| @poly[i] }
        edges = tri.flat_map { |ps| edge_keys(ps) }.uniq.flat_map { |x| @need[x] }
        lay = picks[0].layer
        title = label(j[:fit], j[:color], tri)
        box = j[:fit].is_a?(Hash) && !j[:mixed] ? redraw(j[:fit], picks[0].material) : nil
        if box
          @trash.concat(picks).concat(edges)
          @stat['直管重畫'] += 1
          @stat['新面數'] += SEG + 2
        else
          box = @ents.add_group(picks + edges)
          raise "#{title} 包群組失敗" unless box
          fs = Kit.faces(box.definition.entities)
          raise "#{title} 面數不符：#{picks.size} → #{fs.size}" unless fs.size == picks.size
          was = range(tri)
          now = range(fs.map { |f| polygon(f, box.transformation) })
          raise "#{title} 位置不符" unless was.zip(now).all? { |p, q| (p - q).abs * @k < 0.1 }
          soften(box)
          @stat['隱藏線條'] += 1
          @stat['新面數'] += picks.size
        end
        box.name = title
        box.layer = lay if lay
        @stat['原面數'] += picks.size
      end

      def range(tri)
        pts = tri.flatten(1)
        (0..2).flat_map { |i| pts.map { |p| p[i] }.minmax }
      end

      def label(c, col, tri)
        cn = NAMES[col] || col
        return "管_#{cn}_#{(c[:r] * 2 * @k).round}mm_#{(c[:len] * @k / 1000).round(2)}m" if c.is_a?(Hash)
        r = range(tri)
        d = [r[1] - r[0], r[3] - r[2], r[5] - r[4]].map { |v| v * @k }.sort
        return "管串_#{cn}_#{d[1].round}mm_#{(d[2] / 1000).round(2)}m" if d[1] < 400 && d[2] > d[1] * 5
        "管串_#{cn}_範圍#{(d[2] / 1000).round(2)}x#{(d[1] / 1000).round(2)}m"
      end

      # 重畫成圓柱；尺寸或位置不符時刪掉新群組並回傳 nil，原面不動
      def redraw(c, mat)
        box = @ents.add_group
        good = begin
          cylinder(box, c, mat)
        rescue StandardError
          false
        end
        return box if good
        @ents.erase_entities([box])
        nil
      end

      def cylinder(box, c, mat)
        ge = box.definition.entities
        f = ge.add_face(ge.add_circle(Geom::Point3d.new(*c[:base]), Geom::Vector3d.new(*c[:ax]), c[:r], SEG))
        f.pushpull(c[:len] * (dot(avec(polygon(f)), c[:ax]) > 0 ? 1 : -1))
        # 底面有時會在推拉後消失，補回
        if Kit.faces(ge).size == SEG + 1
          ge.add_face(ge.to_a.select { |e| Kit.edge?(e) && [e.start, e.end].all? { |v| dot(sub(Pipes.xyz(v.position), c[:base]), c[:ax]).abs * @k < 0.05 } })
        end
        fs = Kit.faces(ge)
        pts = fs.flat_map { |x| polygon(x, box.transformation).map { |p| sub(p, c[:base]) } }
        h = pts.map { |p| dot(p, c[:ax]) }.minmax
        return false unless fs.size == SEG + 2 && h[0].abs * @k < 0.1 && (h[1] - c[:len]).abs * @k < 0.1
        return false unless pts.all? { |p| (Math.sqrt([dot(p, p) - dot(p, c[:ax])**2, 0].max) - c[:r]).abs * @k < 0.1 }
        fs.each { |x| x.material = mat } if mat
        ge.to_a.each do |e|
          next unless Kit.edge?(e)
          d = sub(Pipes.xyz(e.end.position), Pipes.xyz(e.start.position))
          hide(e) if dot(d, c[:ax]).abs > len(d) * 0.99
        end
        true
      end

      # 柔化夾角 45 度以內的線
      def soften(grp)
        t = grp.transformation
        by = Hash.new { |h, x| h[x] = [] }
        all = grp.definition.entities.to_a
        all.each do |e|
          next unless Kit.face?(e)
          ps = polygon(e, t)
          n = unit(avec(ps))
          edge_keys(ps).each { |x| by[x] << n }
        end
        all.each do |e|
          next unless Kit.edge?(e)
          v = by.fetch(ekey(*[e.start, e.end].map { |q| Pipes.xyz(q.position.transform(t)) }), [])
          hide(e) if v.size == 2 && v.all? && dot(v[0], v[1]).abs > 0.7
        end
      end

      def hide(e)
        e.soft = true
        e.smooth = true
      end
    end
  end
end
