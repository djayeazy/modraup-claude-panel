# 匯入/更新 疊圖：載入模型檔當元件，放在原點；已有同名的舊元件就移到關閉的圖層，不刪除。只給選單指令用。
require 'tmpdir'
require 'fileutils'

module ScriptRunner
  module Kit
    class Overlay
      OLD = '停用_疊圖舊版'

      attr_reader :key, :replaced

      def initialize(path)
        @path = path.to_s
        base = File.basename(Kit.u(@path), '.*')
        Kit.stop!('請選 .osk3d 或 .skp 模型檔') unless @path =~ /\.(osk3d|skp)\z/i && File.file?(@path)
        Kit.stop!('選到的是目前開啟的模型') if File.expand_path(@path) == File.expand_path(Sketchup.active_model.path.to_s)
        # 版次不同也算同一個疊圖：電氣_v1_00 與 電氣_v1_01 都是「電氣」
        @key = base.sub(/_v\d.*\z/i, '')
      end

      # 最外層目前使用中的舊元件
      def current
        re = /\A#{Regexp.escape(@key)}(_v\d.*|#\d+)?\z/i
        Sketchup.active_model.entities.to_a.select { |e| Kit.inst?(e) && Kit.u(e.definition.name) =~ re && Kit.layer(e) != OLD }
      end

      # 試算和正式都走這裡，差別只在外層是 MK.dry 或 MK.op。核對不符就 raise
      def swap
        m = Sketchup.active_model
        old = current
        raise "最外層有 #{old.size} 個「#{@key}」元件，應為 0 或 1 個，請先整理" if old.size > 1
        n0 = m.entities.length
        names = layers
        d = fetch(m.definitions)
        raise '載入的檔案是空的' if d.entities.to_a.empty?
        fresh = layers - names
        clash = fresh.select { |x| x =~ /\A(.+)#\d+\z/ && names.include?($1) }
        raise "圖層沒有合併，多出 #{clash.first(5).join('、')}" if clash.any?
        i = m.entities.add_instance(d, Geom::Transformation.new)
        raise '新元件不在原點' unless Kit.at_origin?(i.transformation)
        if old.any?
          i.layer = old[0].layer
          Kit.set_layer(old, OLD, true)
        end
        raise "最外層物件 #{n0} → #{m.entities.length}，應多 1 個" unless m.entities.length == n0 + 1
        left = current
        raise "換完後使用中的「#{@key}」有 #{left.size} 個，應為 1 個" unless left.size == 1
        kept = m.entities.to_a.count { |e| Kit.inst?(e) && Kit.layer(e) == OLD }
        @replaced = old.any?
        [@replaced ? "更新：換掉舊的「#{@key}」" : "第一次匯入「#{@key}」：這個模型裡沒有舊的", *warnings(d),
         "新元件：#{Kit.u(d.name)}，第一層 #{d.entities.to_a.size} 個物件，放在原點，圖層 #{Kit.layer(i)}",
         old.any? ? "舊元件：#{Kit.u(old[0].definition.name)} 移到關閉的圖層「#{OLD}」（該圖層共 #{kept} 個）" : nil,
         "圖層：#{fresh.empty? ? '沒有新增' : "新增 #{fresh.size} 個 #{fresh.first(12).join('、')}"}"].compact
      end

      private

      # 沒有舊元件可能是開錯模型；兩邊都有樓層群組就會和現有結構重疊
      def warnings(d)
        out = []
        out << '注意：如果你是要換掉舊版，可能開錯模型了，請按「否」並確認上面的檔名' unless @replaced
        mine = Kit.floors.map { |f| Kit.name(f) }
        same = d.entities.to_a.select { |e| Kit.inst?(e) && Kit.name(e) =~ FLOOR }.map { |e| Kit.name(e) } & mine
        out << "注意：會和現有結構重疊。匯入的檔案和目前模型都有樓層 #{same.first(6).join('、')}#{same.size > 6 ? "…共 #{same.size} 層" : ''}；舊的樓層群組不會被移走" if same.any?
        out
      end

      def layers
        Sketchup.active_model.layers.to_a.map { |l| Kit.u(l.name) }
      end

      # 同一路徑載入過時，ModraUp 會傳回同一個定義（2026-12-26 實測）；若是模型原有的，或是試算取消後已失效的，改從暫存副本再讀一次
      def fetch(defs)
        before = defs.to_a
        d = defs.load(@path)
        stale = lambda { |x| before.include?(x) || (x.respond_to?(:valid?) && !x.valid?) }
        if stale.call(d)
          Dir.mktmpdir do |dir|
            copy = File.join(dir, File.basename(@path))
            FileUtils.cp(@path, copy)
            d = defs.load(copy)
          end
          raise '載入後仍是模型裡原有的元件：檔案內容可能沒有變，或 ModraUp 沒有重新讀取' if stale.call(d)
        end
        raise 'ModraUp 沒有載入這個檔案' unless d.respond_to?(:entities)
        d
      end
    end
  end
end
