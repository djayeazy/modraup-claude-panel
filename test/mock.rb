# 模擬 ModraUp 的模型（只做測試需要的部分）。真實的合併與補面行為仍要在 ModraUp 內確認。
module Geom
  class Vector3d
    attr_reader :x, :y, :z
    def initialize(x, y, z) = (@x, @y, @z = x.to_f, y.to_f, z.to_f)
    def %(o) = x * o.x + y * o.y + z * o.z
    def length = Math.sqrt(self % self)
    def -(o) = Vector3d.new(x - o.x, y - o.y, z - o.z)
    def *(o) = Vector3d.new(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)
  end

  class Point3d < Vector3d
    def transform(t)
      m = t.to_a
      Point3d.new(*(0..2).map { |i| m[i] * x + m[i + 4] * y + m[i + 8] * z + m[i + 12] })
    end
  end

  class Transformation
    attr_reader :to_a
    def initialize(a = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]) = @to_a = a.map(&:to_f)
    def self.scaled(s, x = 0, y = 0, z = 0) = new([s, 0, 0, 0, 0, s, 0, 0, 0, 0, s, 0, x, y, z, 1])
    # 只支援旋轉加等比縮放
    def inverse
      a = to_a; s2 = a[0]**2 + a[1]**2 + a[2]**2
      r = (0..2).map { |c| (0..2).map { |k| a[c + k * 4] / s2 } } # r[行][列]
      mv = (0..2).map { |i| -(0..2).sum { |k| a[i * 4 + k] * a[12 + k] / s2 } }
      Transformation.new([*r[0], 0, *r[1], 0, *r[2], 0, *mv, 1])
    end
    def *(o)
      a, b = to_a, o.to_a
      Transformation.new((0..3).flat_map { |c| (0..3).map { |r| (0..3).sum { |i| a[r + i * 4] * b[i + c * 4] } } })
    end
  end
end

module Sketchup
  class Obj
    ALL = []
    attr_accessor :layer, :owner
    def initialize = (ALL << self; @valid = true)
    def valid? = @valid
    def persistent_id = object_id
    def kill = @valid = false
    def set_attribute(d, k, v) = (@at = (@at || {}).merge([d, k] => v); v)
    def get_attribute(d, k) = (@at || {})[[d, k]]
    def self.snap = ALL.map { |o| [o, o.instance_variables.to_h { |v| [v, (x = o.instance_variable_get(v)).is_a?(Array) || x.is_a?(Hash) ? x.dup : x] }] }
    def self.restore(s)
      keep = {}.compare_by_identity
      s.each { |o, iv| keep[o] = true; iv.each { |k, v| o.instance_variable_set(k, v) } }
      ALL.each { |o| o.kill unless keep[o] }
    end
  end

  class Vertex < Obj
    attr_reader :position, :edges
    def initialize(p) = (super(); @position = p; @edges = [])
    def faces = @edges.flat_map(&:faces).uniq
  end

  class Edge < Obj
    attr_accessor :start, :end, :faces, :soft, :smooth
    def initialize(a, b) = (super(); @start = a; @end = b; @faces = []; [a, b].each { |v| v.edges << self })
    def vertices = [@start, @end]
    def soft? = !!@soft
    def hidden? = false
  end

  Loop = Struct.new(:vertices)

  class Face < Obj
    def erase! = owner.drop(self)
    def bounds = nil
    attr_accessor :vertices, :edges, :material, :back_material
    def initialize(vs, es) = (super(); @vertices = vs; @edges = es; es.each { |e| e.faces += [self] })
    def outer_loop = Loop.new(@vertices)
    def loops = [outer_loop]
    def vec
      p0 = @vertices[0].position
      n = [0.0, 0.0, 0.0]
      @vertices.each_cons(2) do |a, b|
        p, q = [a, b].map { |v| [v.position.x - p0.x, v.position.y - p0.y, v.position.z - p0.z] }
        n[0] += (p[1] * q[2] - p[2] * q[1]) / 2; n[1] += (p[2] * q[0] - p[0] * q[2]) / 2; n[2] += (p[0] * q[1] - p[1] * q[0]) / 2
      end
      n
    end
    def area = Math.sqrt(vec.sum { |c| c * c })
    def normal = (a = area; Geom::Vector3d.new(*vec.map { |c| c / a }))
    def plane = (n = normal; p = @vertices[0].position; [n.x, n.y, n.z, -(n % p)])
    def reverse! = @vertices = @vertices.reverse
    def pushpull(d)
      n = normal
      top = @vertices.map { |v| p = v.position; Geom::Point3d.new(p.x + n.x * d, p.y + n.y * d, p.z + n.z * d) }
      bot = @vertices.map(&:position)
      owner.add_face(top)
      bot.each_index { |i| j = (i + 1) % bot.size; owner.add_face([bot[i], bot[j], top[j], top[i]]) }
      Entities.lose_base ? owner.drop(self) : reverse!
    end
  end

  class Entities < Obj
    # lose_base：推拉後底面消失；thin：面積小於此值的配對合併時兩片都被丟掉；swallow：併進相鄰面的配對（測取消）
    class << self; attr_accessor :lose_base, :thin, :swallow; end
    def initialize = (super(); @list = []; @vs = {})
    def to_a = @list.dup
    def each(&b) = @list.dup.each(&b)
    def length = @list.size
    def vertex(p) = (k = [p.x, p.y, p.z].map { |c| (c * 1e5).round }; v = @vs[k]; v && v.valid? ? v : @vs[k] = Vertex.new(p))
    def edge(a, b) = @list.find { |e| false } || (a.edges.find { |e| e.valid? && e.vertices.include?(b) } || put(Edge.new(a, b)))
    def put(o) = (o.owner = self; o.layer ||= Sketchup.active_model.layer0; @list << o; o)
    def add_face(x)
      x = chain(x) if x[0].is_a?(Edge)
      vs = x.map { |p| p.is_a?(Vertex) ? p : vertex(p) }
      es = vs.each_index.map { |i| edge(vs[i], vs[(i + 1) % vs.size]) }
      same = vs[0].faces.find { |f| f.vertices.size == vs.size && (f.vertices - vs).empty? }
      return same if same && @merge_dup
      put(Face.new(vs, es))
    end
    def chain(es)
      es = es.dup; e = es.shift; vs = [e.start, e.end]
      while (n = es.find { |x| x.vertices.include?(vs.last) }) && vs.size < 500
        es.delete(n); vs << (n.vertices - [vs.last])[0]
      end
      vs.pop if vs.first == vs.last
      vs
    end
    def dup_on = (@merge_dup = true; self)
    def add_instance(d, t) = put(ComponentInstance.new(d, t))
    def drop(o)
      return unless o.valid?
      @list.delete(o); o.kill
      if o.is_a?(Face) then o.edges.each { |e| e.faces -= [o] }
      elsif o.is_a?(Edge) then o.vertices.each { |v| v.edges.delete(o) }; o.faces.dup.each { |f| drop(f) }
      end
    end
    def erase_entities(x)
      return x.each { |o| drop(o) } if x.is_a?(Array)
      a, b = x.faces
      return drop(x) unless b
      q = (b.vertices - a.vertices)[0]
      i = a.vertices.index { |v| x.vertices.include?(v) && x.vertices.include?(a.vertices[(a.vertices.index(v) + 1) % 3]) }
      vs = a.vertices.dup.insert(i + 1, q)
      sum = a.area + b.area
      mat, lay = a.material, a.layer
      drop(x)
      return if Entities.thin && sum < Entities.thin
      f = add_face(vs)
      f.material = mat; f.layer = lay
      f.vertices = f.vertices + [vertex(Geom::Point3d.new(9e3, 9e3, 0))] if Entities.swallow && Entities.swallow.call(sum)
    end
    def add_group(list = [])
      g = put(Group.new(Definition.new("Group##{Obj::ALL.size}")))
      ge = g.definition.entities.dup_on
      list.each { |o| next unless o.is_a?(Face); f = ge.add_face(o.vertices.map { |v| v.position }); f.material = o.material; f.layer = o.layer }
      list.select { |o| o.is_a?(Face) }.each { |o| drop(o) }
      list.select { |o| o.is_a?(Edge) && o.faces.empty? }.each { |o| drop(o) }
      g
    end
    def add_circle(c, n, r, seg)
      ax = [n.x, n.y, n.z].map { |v| v / n.length }
      t = ax[0].abs < 0.9 ? [1.0, 0, 0] : [0, 1.0, 0]
      cr = ->(p, q) { [p[1] * q[2] - p[2] * q[1], p[2] * q[0] - p[0] * q[2], p[0] * q[1] - p[1] * q[0]] }
      a = cr.(ax, t); l = Math.sqrt(a.sum { |v| v * v }); a.map! { |v| v / l }; b = cr.(ax, a)
      vs = seg.times.map { |i| w = 2 * Math::PI * i / seg; vertex(Geom::Point3d.new(*(0..2).map { |k| [c.x, c.y, c.z][k] + r * (Math.cos(w) * a[k] + Math.sin(w) * b[k]) })) }
      vs.each_index.map { |i| edge(vs[i], vs[(i + 1) % seg]) }
    end
  end

  class Definition < Obj
    attr_accessor :name, :entities, :instances
    def initialize(n) = (super(); @name = n; @entities = Entities.new; @instances = [])
  end

  class Group < Obj
    attr_accessor :definition, :name, :transformation, :material
    def initialize(d, t = Geom::Transformation.new) = (super(); @definition = d; @transformation = t; @name = ''; d.instances += [self])
    def make_unique = self
  end

  Named = Struct.new(:name) { attr_writer :visible; attr_accessor :folder; def visible? = @visible != false; def ==(o) = equal?(o) }
  class Named
    # 圖層資料夾的子資料夾
    def folders = @subs || []
    def add_folder(n) = (@subs ||= []).push(Named.new(n)).last
  end
  class ComponentInstance < Group; end
  class Definitions
    class << self; attr_accessor :files, :cache; end
    self.files = {}
    def initialize = @l = []
    def to_a = @l.dup
    def load(p)
      return @dead[p] if Definitions.cache == :dead && (@dead ||= {})[p]
      return @l.find { |d| d.valid? && d.name.start_with?(File.basename(p, '.*')) } || raise('x') if Definitions.cache == :always || (Definitions.cache == p && @l.any?)
      d = Definition.new(File.basename(p, '.*') + (@l.empty? ? '' : "##{@l.size}"))
      Definitions.files.fetch(File.basename(p)).call(d)
      @l += [d]
      (@dead ||= {})[p] = d
      d
    end
    def forget = @l.select!(&:valid?)
  end

  class Layers
    include Enumerable
    def initialize = @h = {}
    def add(n) = @h[n] ||= Named.new(n)
    def [](n) = @h[n]
    def to_a = @h.values
    def snap = @h.dup
    def back(h) = @h = h
    def drop(n) = @h.delete(n)
    def add_folder(n) = (@fd ||= []).push(Named.new(n)).last
    def folders = @h.keys.map { |k| k[/\A[^_]+/] }.uniq.map { |f| Named.new("#{f} 結構") } + (@fd || [])
  end

  class Model
    attr_accessor :entities, :layers, :active_path, :path, :ops, :layer0
    def initialize = (@layer0 = Named.new('Layer0'); @layers = Layers.new; @path = '/x/demo_v1_03.osk3d'; @ops = []; @selection = [])
    def title = File.basename(path, '.*')
    def modified? = false
    def active_view = @active_view ||= Object.new
    attr_accessor :selection
    def definitions = @definitions ||= Definitions.new
    def find_entity_by_persistent_id(i) = Obj::ALL.find { |o| o.valid? && o.persistent_id == i }
    # 模型屬性與復原紀錄；attrs 每次都換新的 Hash，舊的可直接留著當快照
    def attrs = @attrs ||= {}
    def get_attribute(d, k, v = nil) = attrs.fetch([d, k], v)
    def set_attribute(d, k, v) = (@attrs = attrs.merge([d, k] => v); v)
    def undos = @undos ||= []
    def redos = @redos ||= []
    def undo = (s = undos.pop) && (redos << @attrs; @attrs = s)
    def redo = (s = redos.pop) && (undos << @attrs; @attrs = s)
    def start_operation(n, _ = nil) = (@snap = Obj.snap; @lay = @layers.snap; @was = attrs; @ops << [n, nil])
    def commit_operation = (undos << @was; redos.clear; @ops.last[1] = :commit)
    def abort_operation = (@attrs = @was; Obj.restore(@snap); @layers.back(@lay); definitions.forget; @ops.last[1] = :abort)
  end

  class << self
    attr_accessor :active_model
    def send_action(a) = { 'editUndo:' => :undo, 'editRedo:' => :redo }[a].then { |x| x ? (active_model.send(x); true) : false }
    def reset
      Obj::ALL.clear
      Entities.lose_base = Entities.thin = Entities.swallow = nil
      self.active_model = Model.new
      active_model.entities = Entities.new
      active_model
    end
  end
end

# ---- 造模型的小工具（單位 mm，寫進群組時除以縮放） ----
module Build
  module_function

  MAT = Hash.new { |h, k| h[k] = Sketchup::Named.new("CAD RGB #{k}") }

  def floor(name, s = 0.1)
    d = Sketchup::Definition.new("#{name}_def")
    g = Sketchup.active_model.entities.put(Sketchup::Group.new(d, Geom::Transformation.scaled(s, 5, 7, 0)))
    g.name = name
    %w[柱 梁 牆 樓板].each { |k| Sketchup.active_model.layers.add("#{name}_#{k}") }
    g
  end

  def sub(parent, name, defn = nil)
    g = parent.definition.entities.put(Sketchup::Group.new(defn || Sketchup::Definition.new(name)))
    g.name = name
    g
  end

  def face(ents, pts, s, mat = nil)
    f = ents.add_face(pts.map { |p| Geom::Point3d.new(*p.map { |v| v / 25.4 / s }) })
    f.material = mat && MAT[mat]
    f
  end

  # 三角化的方塊，12 片
  def box(ents, o, d, s, mat = nil)
    x, y, z = o
    a, b, c = d
    v = [[x, y, z], [x + a, y, z], [x + a, y + b, z], [x, y + b, z]]
    w = v.map { |p| [p[0], p[1], p[2] + c] }
    quads = [v.reverse, w] + (0..3).map { |i| j = (i + 1) % 4; [v[i], v[j], w[j], w[i]] }
    quads.flat_map { |q| [face(ents, [q[0], q[1], q[2]], s, mat), face(ents, [q[0], q[2], q[3]], s, mat)] }
  end

  # 三角化的圓管；bend 不為 0 時中間折一個角度（不是單純直管）
  def pipe(ents, o, dir, dia, len, s, mat, bend = 0)
    l = Math.sqrt(dir.sum { |v| v * v })
    ax = dir.map { |v| v / l }
    t = ax[0].abs < 0.9 ? [1.0, 0, 0] : [0, 1.0, 0]
    cr = ->(p, q) { [p[1] * q[2] - p[2] * q[1], p[2] * q[0] - p[0] * q[2], p[0] * q[1] - p[1] * q[0]] }
    a = cr.(ax, t); m = Math.sqrt(a.sum { |v| v * v }); a.map! { |v| v / m }
    b = cr.(ax, a)
    ring = ->(h, off) { 24.times.map { |i| w = 2 * Math::PI * i / 24; (0..2).map { |k| o[k] + ax[k] * h + a[k] * (off + dia / 2.0 * Math.cos(w)) + b[k] * dia / 2.0 * Math.sin(w) } } }
    rings = bend.zero? ? [ring.(0, 0), ring.(len, 0)] : [ring.(0, 0), ring.(len / 2.0, 0), ring.(len, bend)]
    rings.each_cons(2) { |p, q| 24.times { |i| j = (i + 1) % 24; face(ents, [p[i], p[j], q[j]], s, mat); face(ents, [p[i], q[j], q[i]], s, mat) } }
    (1..22).each { |i| face(ents, [rings[0][0], rings[0][i + 1], rings[0][i]], s, mat); face(ents, [rings[-1][0], rings[-1][i], rings[-1][i + 1]], s, mat) }
  end
end
