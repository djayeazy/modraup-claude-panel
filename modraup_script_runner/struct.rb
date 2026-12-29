# 共用函式庫：把一個群組（或一塊相連的散面）依面分成牆、樓板、梁、柱，兩類以上就拆成獨立群組。
# 面板上方「分離」鈕用的就是這裡；腳本也能用 MK.struct_plan／MK.struct_split。
module ScriptRunner
  module Kit
    STRUCT = { :min => 0.5, :overlap => 2.0 }.freeze

    class << self
      # 唯讀：target 為樓層第一層的群組或一片散面（散面取整塊相連的）。
      # 回傳 { :floor, :target, :loose, :n, :by => { 類別 => [片數, m²] }, :kinds, :keep, :key }
      def struct_plan(target, opt = {})
        o = STRUCT.merge(opt)
        fl, list, t, loose = struct_source(target)
        cls = struct_classes(list, t)
        k2 = (scale(t) * M)**2
        by = Hash.new { |h, c| h[c] = [0, 0.0] }
        list.each { |f| x = by[cls[f] || '分不出來']; x[0] += 1; x[1] += f.area * k2 }
        kinds = by.keys.reject { |c| c == '分不出來' }.select { |c| by[c][1] >= o[:min] }
        keep = kinds.max_by { |c| by[c][1] }
        { :floor => name(fl), :target => target, :loose => loose, :n => list.size, :by => by, :kinds => kinds, :keep => keep,
          :name => loose ? '' : name(target), :key => [list.size, kinds.sort.map { |c| [c, by[c][0]] }] }
      end

      # 會修改模型（自己是一步操作，不要包 MK.op）：照 struct_plan 拆開。最多的一類留在原群組並改名「樓層_類別_NN」，
      # 其他類別照原座標重建到新群組再從原群組刪掉；散面先整塊包成群組。expect 給試算的 :key，數量不同就停止。
      def struct_split(target, opt = {}, expect = nil)
        raise ArgumentError, 'MK.struct_split 自己是一步操作，不要放在 MK.op 或 MK.dry 裡' if @in_op
        o = STRUCT.merge(opt)
        plan = struct_plan(target, o)
        stop!('數量和試算不同，沒有修改') if expect && expect != plan[:key]
        stop!('分不出牆、樓板、梁、柱，沒有修改') if plan[:kinds].empty?
        m = Sketchup.active_model
        fl = floor(plan[:floor])
        fents = fl.definition.entities
        insts = fents.to_a.select { |e| inst?(e) }
        fn = plan[:floor]
        seq = Hash.new { |h, c| h[c] = insts.map { |e| name(e) =~ /\A#{Regexp.escape(fn)}_#{c}_(\d+)\z/ ? $1.to_i : 0 }.max.to_i }
        tag = lambda { |c| m.layers["#{fn}_#{c}"] || m.layers.add("#{fn}_#{c}") }
        op('分離結構') do
          if plan[:loose]
            src = struct_source(target)[1]
            dup = duplicates(src)
            g = fents.add_group(src + src.flat_map(&:edges).uniq)
            raise '散面包群組失敗' unless g
            n = faces(g.definition.entities).size
            raise "散面包進 #{n} 片，應 #{src.size - dup.size} 片" unless n == src.size - dup.size
          else
            g = target
          end
          t = fl.transformation * g.transformation
          k2 = (scale(t) * M)**2
          ge = g.definition.entities
          all = faces(ge)
          cls = struct_classes(all, t)
          by = all.group_by { |f| cls[f] || '分不出來' }
          sq = lambda { |l| area(l) * k2 }
          # 散面包群組時重複面會併掉，類別片數可能少幾片；類別要一樣
          kinds = plan[:kinds].select { |c| by[c] }
          raise "包成群組後類別變了（#{kinds.join('、')}）" unless kinds.sort == plan[:kinds].sort
          a0 = sq.call(all)
          made = []
          moved = 0.0
          (kinds - [plan[:keep]]).each do |c|
            src = by[c]
            ng = fents.add_group
            ng.transformation = g.transformation
            r = rebuild(src, ng, t)
            raise "#{c}：#{r[:failed].size} 片無法重建" unless r[:failed].empty?
            raise "#{c}：同平面重疊併掉 #{r[:overlap].round(2)} m²，超過 #{o[:overlap]} m²" if r[:overlap] > o[:overlap]
            ng.name = format('%s_%s_%02d', fn, c, seq[c] += 1)
            ng.layer = tag.call(c)
            edges = src.flat_map(&:edges).uniq
            a = sq.call(src)
            ge.erase_entities(src)
            ge.erase_entities(edges.select { |e| e.valid? && e.faces.empty? })
            moved += a
            made << [c, name(ng), src.size, a, r[:overlap]]
          end
          left = sq.call(faces(ge))
          raise "原群組剩 #{left.round(2)} m²，應剩 #{(a0 - moved).round(2)} m²" unless (left - (a0 - moved)).abs < 0.05
          old = plan[:loose] ? '散面' : name(g)
          g.name = format('%s_%s_%02d', fn, plan[:keep], seq[plan[:keep]] += 1)
          g.layer = tag.call(plan[:keep])
          plan.merge(:made => made, :kept => [plan[:keep], old, name(g), faces(ge).size, left], :odd => (by['分不出來'] || []).size)
        end
      end

      def struct_text(r)
        head = "#{r[:floor]}／#{r[:loose] ? "散面（相連 #{r[:n]} 片）" : r[:name]}：#{r[:by].map { |c, (n, a)| "#{c} #{n} 片 #{a.round(1)} m²" }.join('、')}"
        return "#{head}\n分不出牆、樓板、梁、柱，不處理" if r[:kinds].empty?
        unless r[:kept]
          plan = r[:kinds].size == 1 ? "只有一類，不用拆，#{r[:loose] ? '包成群組並' : ''}改名為 #{r[:floor]}_#{r[:keep]}_NN" :
            "會拆成 #{r[:kinds].size} 個群組：#{r[:keep]}留在#{r[:loose] ? '新包的' : '原'}群組，#{(r[:kinds] - [r[:keep]]).join('、')}各自重建成新群組"
          return "#{head}\n#{plan}"
        end
        lines = r[:made].map { |c, n, k, a, ov| "  #{c} → #{n}：#{k} 片 #{a.round(1)} m²#{ov > 0.05 ? "（重疊併掉 #{ov.round(2)} m²）" : ''}" }
        c, old, now, k, a = r[:kept]
        lines << "  #{c} 留在原群組：#{old} → #{now}（#{k} 片 #{a.round(1)} m²#{r[:odd] > 0 ? "，含分不出來的 #{r[:odd]} 片" : ''}）"
        ([head] + lines).join("\n")
      end

      private

      # [樓層, 面, 換算, 是否散面]
      def struct_source(target)
        stop!('請選一個群組或一片散面') unless target && target.valid?
        fl = floors.find { |f| f.definition.entities.to_a.include?(target) }
        stop!('要選樓層群組第一層裡的群組或散面（不是更深的子群組）') unless fl
        if face?(target)
          blk = loose_groups(fl).find { |b| b[:faces].include?(target) }
          return [fl, blk[:faces], fl.transformation, true]
        end
        stop!('要選群組或散面') unless target.is_a?(Sketchup::Group)
        stop!("#{name(target)} 的定義被 #{target.definition.instances.size} 處共用，不能拆") if target.definition.instances.size > 1
        [fl, faces(target.definition.entities), fl.transformation * target.transformation, false]
      end

      # 每片面的類別：
      # 大水平面（≥2 m²、兩邊 ≥1 m）＝樓板；高 ≥2 m 的垂直面相連成塊，平面兩邊都 ≤1.5 m 是柱、其他是牆；
      # 高 0.3～2 m 的垂直面是梁，但兩條以上的邊接樓板、高 ≤0.8 m 的是樓板側邊；其餘小面跟著相鄰最多的類別（最多 5 輪）
      def struct_classes(list, t)
        k2 = (scale(t) * M)**2
        info = {}
        list.each do |f|
          ps = f.vertices.map { |v| meter(v.position, t) }
          lo = (0..2).map { |a| ps.map { |p| p[a] }.min }
          hi = (0..2).map { |a| ps.map { |p| p[a] }.max }
          info[f] = { :nz => turn(f.normal, t)[2].abs, :lo => lo, :hi => hi, :h => hi[2] - lo[2], :a => f.area * k2 }
        end
        mine = {}
        list.each { |f| mine[f] = true }
        nb = lambda { |f| f.edges.flat_map(&:faces).uniq.select { |o| o != f && mine[o] } }
        cls = {}
        list.each do |f|
          x = info[f]
          if x[:nz] > 0.999
            cls[f] = '樓板' if x[:a] >= 2.0 && [x[:hi][0] - x[:lo][0], x[:hi][1] - x[:lo][1]].min >= 1.0
          elsif x[:nz] < 0.01
            cls[f] = x[:h] >= 2.0 ? '高' : (x[:h] >= 0.3 ? '梁側' : nil)
          end
        end
        seen = {}
        list.select { |f| cls[f] == '高' }.each do |f0|
          next if seen[f0]
          part = []
          todo = [f0]
          until todo.empty?
            f = todo.pop
            next if seen[f]
            seen[f] = true
            part << f
            todo.concat(nb.call(f).select { |o| cls[o] == '高' && !seen[o] })
          end
          dx = part.map { |f| info[f][:hi][0] }.max - part.map { |f| info[f][:lo][0] }.min
          dy = part.map { |f| info[f][:hi][1] }.max - part.map { |f| info[f][:lo][1] }.min
          part.each { |f| cls[f] = [dx, dy].max <= 1.5 ? '柱' : '牆' }
        end
        list.select { |f| cls[f] == '梁側' }.each do |f|
          cls[f] = nb.call(f).count { |o| cls[o] == '樓板' } >= 2 && info[f][:h] <= 0.8 ? '樓板' : '梁'
        end
        5.times do
          left = list.reject { |f| cls[f] }
          break if left.empty?
          left.each do |f|
            c = nb.call(f).map { |o| cls[o] }.compact.group_by(&:itself).max_by { |_, v| v.size }
            cls[f] = c[0] if c
          end
        end
        cls
      end
    end
  end
end
