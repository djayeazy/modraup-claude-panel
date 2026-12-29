# 共用函式庫的物件部分：依群組分面、平面索引、標記、建方塊。腳本一樣以 MK 呼叫。
module ScriptRunner
  module Kit
    # 平面格網索引：先放進一批有 :lo、:hi 的項目（公尺），再問某個範圍碰到哪些。只看 X、Y，不看高度
    class RectIndex
      def initialize(items, cell)
        @cell = cell.to_f
        @items = items.to_a
        @grid = {}
        @items.each_with_index { |x, i| cells(x[:lo], x[:hi]) { |k| (@grid[k] ||= []) << i } }
      end

      # 和範圍重疊或相距 gap 公尺以內的項目，照原順序
      def near(lo, hi, gap = 0.0)
        a = [lo[0] - gap, lo[1] - gap]
        b = [hi[0] + gap, hi[1] + gap]
        hit = {}
        cells(a, b) { |k| (@grid[k] || []).each { |i| hit[i] = true } }
        hit.keys.sort.map { |i| @items[i] }.select { |x| x[:lo][0] <= b[0] && x[:hi][0] >= a[0] && x[:lo][1] <= b[1] && x[:hi][1] >= a[1] }
      end

      private

      def cells(lo, hi)
        ((lo[0] / @cell).floor..(hi[0] / @cell).floor).each { |i| ((lo[1] / @cell).floor..(hi[1] / @cell).floor).each { |j| yield [i, j] } }
      end
    end

    class << self
      # 唯讀：root 往下的面，依「所在群組」分組；root 第一層的散面改依相連分組。篩選區塊與 hidden 同 world_faces
      # 每筆 { :name, :inst 所在群組, :loose 是否第一層散面, :path, :t, :faces（world_faces 的項目）, :lo, :hi, :size, :area }，單位 m
      def containers(root, depth = 4, hidden = false, &pick)
        list = world_faces(root, depth, hidden, &pick)
        list.group_by { |x| [x[:inst], x[:path], x[:t].to_a.map { |v| v.to_f.round(6) }] }.flat_map do |(inst, path, _), xs|
          loose = inst == root
          sets = loose ? connected(xs.map { |x| x[:f] }).map { |ids| ids.map { |i| xs[i] } } : [xs]
          sets.map do |s|
            lo = (0..2).map { |a| s.map { |x| x[:lo][a] }.min }
            hi = (0..2).map { |a| s.map { |x| x[:hi][a] }.max }
            { :name => path.last, :inst => inst, :loose => loose, :path => path, :t => s[0][:t], :faces => s, :lo => lo, :hi => hi,
              :size => (0..2).map { |a| hi[a] - lo[a] }, :area => s.inject(0.0) { |n, x| n + x[:area] } }
          end
        end
      end

      # 唯讀：items 每筆要有 :lo、:hi（containers、world_faces、loose_groups 的結果可直接用）。用 .near(lo, hi, 間距) 查
      def rect_index(items, cell = 5.0)
        RectIndex.new(items, cell)
      end

      # 會修改模型，要放在 MK.op 或 MK.dry 裡：在物件上記 MK/來源＝value，之後用 marked 找回。回傳個數
      def mark(list, value, key = '來源')
        raise ArgumentError, 'MK.mark 要放在 MK.op 或 MK.dry 裡' unless @in_op
        raise ArgumentError, "「#{WAS}」由 MK.set_layer 使用，請換一個名稱" if key == WAS
        list = [list].flatten
        list.each { |e| e.set_attribute('MK', key, value) }
        bad = list.count { |e| u(e.get_attribute('MK', key)) != u(value) }
        raise "標記「#{key}」有 #{bad} 個物件沒有寫入" if bad > 0
        list.size
      end

      # 唯讀：root（或陣列）往下找有標記的群組、元件與面；value 不給就不限內容。關閉的圖層也找
      def marked(root, value = nil, key = '來源', depth = 4)
        out = []
        seen = {}
        walk = lambda do |d, level|
          next if seen[[d, level]]
          seen[[d, level]] = true
          d.entities.to_a.each do |e|
            next if !(face?(e) || inst?(e)) || skip_layer?(e, true)
            v = e.get_attribute('MK', key)
            out << e if !v.nil? && (value.nil? || u(v) == u(value))
            walk.call(e.definition, level + 1) if inst?(e) && level < depth
          end
        end
        [root].flatten.each { |r| walk.call(r.definition, 1) }
        out.uniq
      end

      # 會修改模型，要放在 MK.op 或 MK.dry 裡：照實際座標 lo、hi（公尺）建 6 面方塊，法線朝外。回傳 6 片面
      # where：空群組或它的 entities；t：where 的內容換算到實際座標的 transformation（樓層裡新增的群組就給樓層的）
      def box(where, lo, hi, t = Geom::Transformation.new)
        raise ArgumentError, 'MK.box 要放在 MK.op 或 MK.dry 裡' unless @in_op
        raise "方塊尺寸不對：#{lo.inspect} ～ #{hi.inspect}" unless (0..2).all? { |i| hi[i] - lo[i] >= 0.001 }
        ents = inst?(where) ? where.definition.entities : where
        raise 'MK.box 的目標群組要是空的' unless faces(ents).empty?
        inv = t.inverse
        pts = [lo, hi].flat_map { |c| [[lo[0], lo[1]], [hi[0], lo[1]], [hi[0], hi[1]], [lo[0], hi[1]]].map { |x, y| Geom::Point3d.new(x / M, y / M, c[2] / M).transform(inv) } }
        [[0, 1, 2, 3], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]].each { |q| ents.add_face(q.map { |i| pts[i] }) }
        fs = faces(ents)
        raise "方塊只有 #{fs.size} 面，應為 6" unless fs.size == 6
        mid = middle(pts)
        fs.each { |f| f.reverse! if dot(xyz(f.normal), minus(middle(f.vertices.map(&:position)), mid)) < 0 }
        off = fs.flat_map(&:vertices).map { |v| meter(v.position, t) }.map { |p| (0..2).map { |i| [(p[i] - lo[i]).abs, (p[i] - hi[i]).abs].min }.max }.max
        raise "方塊位置差 #{(off * 1000).round(1)} mm" if off > 0.001
        fs
      end

      private

      def middle(pts)
        a = pts.map { |p| xyz(p) }
        (0..2).map { |i| a.map { |p| p[i] }.inject(:+) / a.size }
      end

      # 依共用邊把面分組，回傳各組的索引
      def connected(fs)
        idx = {}
        fs.each_with_index { |f, i| idx[f] = i }
        par = (0...fs.size).to_a
        root = lambda { |x| x = par[x] = par[par[x]] while par[x] != x; x }
        fs.each_with_index do |f, i|
          f.edges.each { |e| e.faces.each { |o| (j = idx[o]) && par[root.call(i)] = root.call(j) } }
        end
        (0...fs.size).group_by { |i| root.call(i) }.values
      end
    end
  end
end
