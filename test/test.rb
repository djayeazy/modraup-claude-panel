# 執行：見 README。HOME 要指到暫存資料夾，避免寫到真正的 modraup。
require 'tmpdir'
ENV['HOME'] = Dir.mktmpdir
require_relative 'mock'
$box = []
$input = nil
$yes = 6
module UI
  Menu = Struct.new(:items) { def add_submenu(_) = self; def add_item(n, &b) = items[n] = b; def add_separator = nil }
  MENU = Menu.new({})
  def self.menu(_) = MENU
  def self.inputbox(*a) = ($asked = a; $input.is_a?(Proc) ? $input.call(a) : $input)
  def self.messagebox(t, k = nil) = ($box << t; k ? $yes : 1)
end
Sketchup.reset
load File.expand_path('../modraup_script_runner.rb', __dir__)
C = ScriptRunner::Core
ScriptRunner::Settings['自動檢查新版'] = false # 測試不連網
K = ScriptRunner::Kit
OLD = ARGV[0]
$n = $bad = 0
def ok(name, cond, info = nil)
  $n += 1
  return puts("  通過 #{name}") if cond
  $bad += 1
  puts "✗ 失敗 #{name} #{info}"
end
def script(src) = C.run(C.enqueue('測試', src)[:id])
def old(pattern) = script(File.read(Dir[File.join(OLD, pattern)].max, :encoding => 'UTF-8'))
def shape(g) = g.definition.entities.to_a.map { |e| e.is_a?(Sketchup::Group) ? [e.name, e.layer&.name, K.faces(e.definition.entities).size, K.area(K.faces(e.definition.entities)).round(4), e.definition.entities.to_a.count { |x| K.edge?(x) && x.soft? }] : e.class.name }.tally.sort_by(&:to_s)

puts '== 執行器'
r = script("m = MK.guard!\nputs m.title\nout = 1; status = 2; it = 3; moved = 4; t0 = 5")
ok('腳本可用 MK，變數不外洩', r[:status] == 'ok' && r[:text] == 'demo_v1_03', r)
ok('全域沒有 MK', !Object.const_defined?(:MK))
r = script("MK.op('x') { raise '數量不符' }\nputs '不該出現'")
ok('op 內 raise → stopped、模型未改', r[:status] == 'stopped' && r[:text] == '停止，模型未改：數量不符', r)
r = script("MK.op('a') { }\nMK.op('b') { raise '壞' }")
ok('前面已提交時不說模型未改', r[:text] == '停止，前面完成的 1 步保留，這一步未改：壞', r)
r = script("MK.op('x') { nil.foo }")
ok('程式錯誤 → error 且取消', r[:status] == 'error' && r[:text].include?('NoMethodError') && r[:text].include?(':1:') && Sketchup.active_model.ops.last[1] == :abort, r)
r = script("MK.op('x') { exit }")
ok('op 內 exit 會取消', Sketchup.active_model.ops.last[1] == :abort, r)
r = script("MK.op('a') { MK.op('b') { } }")
ok('巢狀 op 被擋下並取消', r[:status] == 'error' && Sketchup.active_model.ops.last == ['a', :abort], r)
r = script("e = MK.try_op('a') { raise '甲' }\nputs e.inspect, MK.try_op('b') { 1 }.inspect")
ok('try_op 不中斷', r[:text] == "\"甲\"\nnil" && r[:status] == 'ok', r)
r = script("begin\n raise '舊寫法'\nrescue StandardError => e\n puts \"停止，模型未改：\#{e.message}\"\nend")
ok('舊腳本寫法仍判為 stopped', r[:status] == 'stopped')
Sketchup.active_model.path = '/x/other.osk3d'
ok('檔名不對就停止', script("MK.guard!('demo_v1')")[:text].include?('demo_v1'))
Sketchup.active_model.path = '/x/demo_v1_03.osk3d'
Sketchup.active_model.active_path = [1]
ok('編輯群組中就停止', script('MK.guard!')[:text].include?('Esc'))
Sketchup.active_model.active_path = nil
%w[op try_op pack_blocks merge_tris merge_hidden clean_pipes set_layer restore_layer mark box].each { |f| ok("MK.#{f} 標為會修改模型", "MK.#{f}(x)" =~ C::MODIFY) }
%w[pack_plan tri_pairs pipe_plan loose_groups hidden_plan containers rect_index marked each_step].each { |f| ok("MK.#{f} 不標修改", "MK.#{f}(x)" !~ C::MODIFY) }
ok('執行中再呼叫會被擋，且不解除忙碌', C.tool('外') { |b| b.puts C.tool('內') { }[:text]; b.puts C.busy? }[:text] == "已有腳本在執行\ntrue")

puts '== 樓層'
def tower
  Sketchup.reset
  %w[RF 10FL B1F GL FS 2FL B2F RF1 1FL].each { |n| Build.floor(n) }
  x = Build.floor('1FL'); x.layer = Sketchup::Named.new('原始模型')
  y = Build.floor('2FL'); y.layer = Sketchup::Named.new('重複_2')
end
tower
ok('由下往上排序並略過原始模型、重複_', K.floors.map(&:name) == %w[FS B2F B1F GL 1FL 2FL 10FL RF1 RF], K.floors.map(&:name))
Build.floor('B1F')
ok('重名樓層會停止', script("MK.floor('B1F')")[:text].include?('找到 2 個'))

puts '== 散面分類包群組'
def blocks(n = 'B1F', s = 0.1)
  f = Build.floor(n, s); e = f.definition.entities
  Build.box(e, [0, 0, 0], [800, 800, 3000], s)          # 柱
  Build.box(e, [5000, 0, 0], [800, 800, 3000], s)       # 柱
  Build.box(e, [0, 5000, 3000], [6000, 400, 700], s)    # 梁
  Build.box(e, [0, 9000, 0], [5000, 250, 3000], s)      # 牆
  Build.box(e, [0, 15000, 0], [5000, 4000, 200], s)     # 樓板
  Build.box(e, [20000, 0, 0], [1200, 1200, 1300], s)    # 其他
  Build.box(e, [30000, 0, 0], [100, 100, 100], s)       # 小件
  Build.box(e, [32000, 0, 0], [2000, 50, 2000], s)      # 薄板
  f
end
Sketchup.reset
f = blocks
pl = K.pack_plan(f)
ok('分類數量', pl[:count] == { '柱' => 2, '梁' => 1, '牆' => 1, '樓板' => 1, '其他' => 1 } && pl[:moved] == 72 && pl[:total] == 96, pl[:count])
if OLD
  t = old('*_old_pack.rb')[:text]
  ok('和 舊版腳本結果相同', t.include?('結構方塊 6 組、72 片（柱 2、樓板 1、梁 1、牆 1、其他 1）') && t.include?('散面 96 片、8 組'), t)
end
r = script("r = MK.pack_blocks(MK.floor('B1F'))\nputs MK.pack_text(r)")
gs = f.definition.entities.to_a.select { |e| K.inst?(e) }
ok('包好 6 組並套標記', r[:status] == 'ok' && gs.map { |g| [g.name, g.layer.name] }.sort == [%w[B1F_未分類_01 Layer0], %w[B1F_柱_01 B1F_柱], %w[B1F_柱_02 B1F_柱], %w[B1F_梁_01 B1F_梁], %w[B1F_牆_01 B1F_牆], %w[B1F_樓板_01 B1F_樓板]].sort, [r, gs.map(&:name)])
ok('散面剩 24 片', K.faces(f.definition.entities).size == 24)
Build.box(f.definition.entities, [9000, 0, 0], [800, 800, 3000], 0.1)
script("MK.pack_blocks(MK.floor('B1F'))")
ok('再跑一次編號接續為 03', f.definition.entities.to_a.select { |e| K.inst?(e) }.map(&:name).sort.include?('B1F_柱_03'))
r = script("MK.pack_blocks(MK.floor('B1F'), {}, [1, 2, 3])")
ok('數量和試算不同就停止', r[:text].include?('數量和試算不同'))

puts '== 三角形併四邊形'
def tris(name = '1FL', dn = 'Group#2942#1')
  f = Build.floor(name)
  g = Build.sub(f, dn, Sketchup::Definition.new(dn))
  4.times { |i| Build.box(g.definition.entities, [i * 3000, 0, 0], [2000, 1000, 500 + i], 0.1) }
  Build.box(g.definition.entities, [20000, 0, 0], [30, 30, 30], 0.1) # 細小，模擬被丟掉
  [f, g]
end
Sketchup.reset
_, g = tris
a0 = K.area(K.faces(g.definition.entities))
Sketchup::Entities.thin = (30 / 2.54)**2 * 1.01
r = script("MK.each_def([MK.floor('1FL')]) { |fl, defs| defs.each { |d| x = MK.merge_tris(d[:defn], d[:scale]); puts x.inspect if x[:pairs] > 0 } }")
ok('24 對併成四邊形、6 對補回', r[:text].gsub(/\s/, '').include?(':24') || r[:text].include?('merged: 24'), r[:text])
ok('面積不變、面數正確', (K.area(K.faces(g.definition.entities)) - a0).abs < 1e-6 && K.faces(g.definition.entities).size == 24 + 12, K.faces(g.definition.entities).size)
new_shape = K.faces(g.definition.entities).map { |x| [x.vertices.size, x.area.round(5)] }.sort
if OLD
  Sketchup.reset
  _, g = tris
  Sketchup::Entities.thin = (30 / 2.54)**2 * 1.01
  r = old('*_old_merge.rb')
  ok('和 舊版腳本結果相同', r[:text].include?('併 24 對、補回 6 對') && K.faces(g.definition.entities).map { |x| [x.vertices.size, x.area.round(5)] }.sort == new_shape, r[:text])
end
Sketchup.reset
_, g = tris
n0 = K.faces(g.definition.entities).size
Sketchup::Entities.swallow = ->(s) { s < (31 / 2.54)**2 }
r = script("x = MK.merge_tris(MK.floor('1FL').definition.entities.to_a[0].definition, 0.1)\nputs x[:error]")
ok('併出不明的面就取消該定義', r[:status] == 'ok' && r[:text].include?('刪邊後物件少') && K.faces(g.definition.entities).size == n0 && g.definition.entities.to_a.all?(&:valid?), r[:text])
Sketchup.reset
f, g = tris
K.faces(g.definition.entities).each_with_index { |x, i| x.layer = Sketchup::Named.new('FS_梁頂') if i.even? }
ok('圖層不同不配對', K.tri_pairs(g.definition, 0.1).empty?)
Sketchup.reset
f, g = tris
Build.sub(Build.floor('2FL'), '共用', g.definition)
Build.sub(g, '子', Sketchup::Definition.new('子'))
Build.sub(f, '管_綠_1', Sketchup::Definition.new('管'))
seen = []
K.each_def(K.floors) { |fl, ds| ds.each { |d| seen << [fl.name, d[:defn].name, d[:shared], d[:scale].round(3)] } }
ok('共用定義只走一次、子群組也標共用、略過管', seen == [['1FL', '1FL_def', false, 0.1], ['1FL', 'Group#2942#1', true, 0.1], ['1FL', '子', true, 0.1], ['2FL', '2FL_def', false, 0.1]], seen)

puts '== 圓管整理'
def pipes(name = 'B2F', s = 0.1)
  f = Build.floor(name, s); e = f.definition.entities
  Build.pipe(e, [0, 0, 0], [1, 0, 0], 114, 3000, s, '0,255,0')
  Build.pipe(e, [0, 2000, 0], [1, 2, 0.5], 60, 1500, s, '153,0,76')
  Build.pipe(e, [0, 9000, 0], [0, 0, 1], 60, 2000, s, '0,255,0', 300)      # 折彎
  Build.pipe(e, [0, 15000, 0], [0, 1, 0], 600, 2000, s, '0,255,0')         # 太粗
  Build.pipe(e, [9000, 0, 0], [0, 1, 0], 90, 2000, s, '255,0,0')           # 未確認的紅
  Build.box(e, [20000, 0, 0], [300, 300, 2000], s, '0,153,204')            # 方形
  Build.box(e, [25000, 0, 0], [300, 300, 2000], s, '200,200,200')          # 建築
  f
end
Sketchup.reset
f = pipes
r = K.pipe_plan(f)
ok('三色：直管 2、其他 1', [r[:straight], r[:other]] == [2, 1] && r[:left] == { '外徑超過 400' => 1, '其他管色 紅' => 1, '方形或平面' => 1 }, r)
ok('14 色：直管 3', K.pipe_plan(f, K::Pipes::ALL)[:straight] == 3)
total = K.faces(f.definition.entities).size
r = script("MK.clean_pipes(MK.floor('B2F'))")
names = f.definition.entities.to_a.select { |e| K.inst?(e) }.map(&:name).sort
ok('名稱與尺寸', names[0, 2] == ['管_深紫紅_60mm_1.5m', '管_綠_114mm_3.0m'] && names[2].start_with?('管串_綠'), names)
ok('只移走管子的面', K.faces(f.definition.entities).size == total - 92 * 2 - (92 + 48), [total, K.faces(f.definition.entities).size])
ok('沒有留下原本的線', f.definition.entities.to_a.count { |e| K.edge?(e) && e.faces.empty? }.zero?)
ok('已整理的不再列入', K.pipe_plan(f)[:key][1, 2] == [0, 0], K.pipe_plan(f))
c = K.fit_pipe(K.faces(f.definition.entities.to_a.find { |e| K.inst?(e) && e.name.start_with?('管_綠') }.definition.entities), 0.1)
ok('fit_pipe 尺寸 114 × 3000', c.is_a?(Hash) && c[:mm] == [114.0, 3000.0], c)
if OLD
  [nil, true].each do |lose|
    Sketchup.reset; a = pipes; Sketchup::Entities.lose_base = lose; script("MK.clean_pipes(MK.floor('B2F'), ScriptRunner::Kit::Pipes::ALL)"); s1 = shape(a)
    Sketchup.reset; b = pipes; pipes('B1F'); Sketchup::Entities.lose_base = lose; r = script(File.read(ENV['OLD_PIPES'], :encoding => 'UTF-8')); s2 = shape(b)
    ok("和 舊版腳本結果相同（底面#{lose ? '消失' : '保留'}）", s1 == s2 && s1.any? { |x| x[0].is_a?(Array) }, [r[:text], s1, s2])
  end
end

puts '== 選單指令'
ok('三個指令都在選單', ScriptRunner::Tools::LIST.values.all? { |t| UI::MENU.items.key?("#{t}…") }, UI::MENU.items.keys)
def menu(kind, input, yes = 6) = ($box.clear; $input = input; $yes = yes; UI::MENU.items["#{ScriptRunner::Tools::LIST[kind]}…"].call; $box.dup)
defaults = ->(a) { a[1] }
Sketchup.reset; f = blocks; blocks('FS')
m = Sketchup.active_model
b = menu(:pack, defaults, 7)
ok('按「否」不修改', b.size == 1 && b[0].include?('6 組、72 片') && m.ops.empty? && !$asked[2][0].include?('FS'), [b, $asked])
b = menu(:pack, defaults)
ok('按「是」才修改', b.size == 2 && b[1].include?('完成 1／1 層') && m.ops == [['B1F 結構方塊包群組', :commit]], [b, m.ops])
b = menu(:pack, defaults)
ok('沒有可做的只通知', b.size == 1 && b[0].include?('沒有可以包群組'), b)
ok('取消參數視窗', menu(:pack, nil).empty?)
ok('數字填錯', menu(:pack, ['B1F', 'abc', '1', '1'])[0].include?('不是數字'))
Sketchup.reset; tris; tris('GL', 'G')
b = menu(:merge, defaults)
ok('併四邊形：略過 GL', b[0].include?('1FL：1 個群組、可併 30 對') && !b[0].include?('GL') && b[1].include?('完成 1／1 個群組'), b)
Sketchup.reset; tris
ok('超過上限略過', menu(:merge, ['1FL', '10'])[0].include?('超過 10 對略過 1'))
Sketchup.reset; pipes
b = menu(:pipes, defaults)
ok('圓管：三色為預設', b[0].include?('直管重畫 2 支') && b[1].include?('直管重畫 2 支、只隱藏線條 1 件'), b)
Sketchup.reset; pipes; Sketchup.active_model.active_path = [1]
ok('編輯群組中不開參數視窗', ($asked = nil; menu(:pipes, defaults)[0].include?('Esc') && $asked.nil?)); Sketchup.active_model.active_path = nil
logs = Dir[File.join(ENV['HOME'], 'Documents/modraup/log/*圓管整理*.json')].map { |x| JSON.parse(File.read(x, :encoding => 'UTF-8')) }
ok('選單指令有紀錄（試算與修改各一）', logs.map { |l| l['script'] }.sort == %w[圓管整理 圓管整理_試算] && logs.all? { |l| l['status'] == 'ok' }, logs)

puts '== v3.4 腳本卡與執行'
r = script("MK.guard!('電氣_v1')")
ok('guard! 可指定檔名開頭', r[:status] == 'stopped' && r[:text].include?('應以 電氣_v1 開頭'), r)
Sketchup.active_model.path = '/x/電氣_v1_00.osk3d'
ok('指定的檔名相符就通過', script("puts MK.guard!('電氣_v1').title")[:status] == 'ok')
Sketchup.active_model.path = '/x/demo_v1_03.osk3d'
n = ->(src) { C.enqueue('條件', src).then { |i| C.skip(i[:id]); i } }
ok('讀出目標模型', [n.("MK.guard!('電氣_v1')")[:target], n.('m = MK.guard!')[:target], n.("# 模型：電氣\nputs 1")[:target], n.("# MK.guard!\nputs 1")[:target]] == ['電氣_v1', '', '電氣', nil])
ok('讀出是否要在最外層', n.('MK.guard!')[:root] && n.("raise '請先離開' if m.active_path")[:root] && n.("MK.stop!('請先按 Esc') if m.active_path")[:root] && !n.('path = m.active_path || []')[:root] && !n.('t = m.active_path ? a : b')[:root] && !n.('puts 1')[:root])
src = "# 查樓層\n# 參數：樓層=B1F｜厚度 = 200\nputs MK.param('樓層') + MK.param('厚度')"
it = C.enqueue('參數', src)
ok('讀出參數', it[:params] == [%w[樓層 B1F], %w[厚度 200]], it[:params])
r = C.run(it[:id], '樓層' => ' 3FL ', '厚度' => '', '亂填' => 'x')
ok('參數帶入，空白用預設，未宣告不收', r[:text] == "參數：樓層=3FL｜厚度=200\n3FL200", r)
ok('沒宣告的參數會停止', script("MK.param('甲')")[:text].include?('沒有宣告參數「甲」'))
ok('find_pid', script("puts MK.find_pid(#{Sketchup.active_model.entities.persistent_id}).class")[:text].include?('Entities') && script('MK.find_pid(1)')[:status] == 'stopped')
ok('改圖層標為會修改，比較與選取不標', 'e.layer = x' =~ C::MODIFY && 'e.layer == x' !~ C::MODIFY && 'm.active_path = [g]' !~ C::MODIFY && 'puts e.visible?' !~ C::MODIFY)

$sent = []
class FakeChat < ScriptRunner::Chat
  public :event, :accept, :permission, :finish, :start
  attr_reader :context, :allowed, :session
  def write(o) = $sent << o
  def spawn(_) = (@pid = 1; @cmd = command)
  def alive? = false
  def shutdown = nil
end
CH = File.join(ENV['HOME'], 'chat')
def chat = FakeChat.new(CH, File.expand_path('../modraup_script_runner/prompt.md', __dir__), -> { '/bin/echo' })
c = chat
DR = File.join(ENV['HOME'], 'Documents/modraup/drafts')
w = ->(f, s) { File.write(File.join(DR, f), s) }
w.('查梁.rb', "# 唯讀\nputs 1")
c.accept("先查梁。\n〔腳本卡：drafts/查梁.rb〕\n請按執行。")
m = c.messages.last
ok('drafts 產生卡片，內容和檔案一致', m['script']['src'] == "# 唯讀\nputs 1" && m['script']['name'] == '查梁.rb' && !m['text'].include?('腳本卡') && C.find(m['script']['id']), m)
w.('查梁.rb', "# 唯讀\nputs 2")
c.sync_drafts
ok('檔案更新後卡片換新版，舊版離開佇列', m['script']['src'].end_with?('puts 2') && m['script']['updated'] && C.find(m['script']['id'])[:src].end_with?('puts 2') && C.waiting.count { |x| x[:name].start_with?('查梁') } == 1, C.waiting.map { |x| x[:name] })
c.accept('〔腳本卡：drafts/查梁.rb〕')
ok('再出一次卡，舊卡標示已換新版', m['script']['status'] == 'replaced' && C.waiting.count { |x| x[:name].start_with?('查梁') } == 1)
m = c.messages.last
cd = -> { c.messages.reverse.find { |x| x['script'] } }
r = C.run(m['script']['id'])
c.script_done(m['script']['id'], r[:status], r[:text], '狀態', r[:log])
again = c.rerun(m['script']['id'])
m = cd.call
ok('執行過的卡可再跑，內容沒變', again && !again[:changed] && again[:mode] == 'read' && C.run(again[:id])[:text] == '2', again)
w.('查梁.rb', "MK.op('x') { }")
again = c.rerun(m['script']['id'])
m = cd.call
ok('再跑時檔案已改：標示並回到待執行', again[:changed] && again[:mode] == 'modify' && m['script']['status'] == 'waiting' && m['script']['updated'])
C.withdraw(again[:id])
[['../CLAUDE.rb', nil], ['沒有這個.rb', nil]].each { |f, _| c.accept("〔腳本卡：drafts/#{f}〕") }
ok('讀不到檔案會說明，不產生卡片', c.messages.last['role'] == 'error' && c.messages.last(3).none? { |x| x['script'] })
File.write(File.join(ENV['HOME'], 'out.rb'), 'puts 9')
File.symlink(File.join(ENV['HOME'], 'out.rb'), File.join(DR, '連結.rb'))
ok('不收捷徑與 drafts 以外的檔案', C.draft('連結.rb').nil? && !C.draft_path?('/etc/a.rb') && !C.draft_path?(File.join(DR, '../CLAUDE.rb')) && C.draft_path?(File.join(DR, '新.rb')))
c.accept("說明\n```ruby\n# 檔名：短.rb\nputs 3\n```")
ok('原本的程式碼區塊仍可用', c.messages.last['script']['name'] == '短.rb')
long = (1..3000).map { |i| "第 #{i} 行" }.join("\n")
$sent.clear
c.script_done(c.messages.last['script']['id'], 'ok', long, '狀態', '/x/log/a.log')
t = c.messages.last['text']
ok('長輸出截斷並附行數與 log', t.size < 6200 && t.include?('全部 3000 行') && t.include?('/x/log/a.log') && t.lines[-2] =~ /\A第 \d+ 行\n\z/, t[-120..])
c.finish(nil)

puts '== v3.4 權限'
req = ->(id, tool, path) { $sent.clear; c.permission(id, 'subtype' => 'can_use_tool', 'tool_name' => tool, 'input' => { 'file_path' => path }) }
c.start('x'); req.('1', 'Write', File.join(DR, 'a.rb'))
ok('寫 drafts 預設仍會問', $sent.empty? && c.ask[:view][:scope].include?('drafts'))
c.answer('1', 'always')
req.('2', 'Edit', File.join(DR, 'b.rb'))
ok('允許後 drafts 不再問', $sent.size == 1 && c.ask.nil?)
req.('3', 'Write', File.join(DR, '../CLAUDE.md'))
ok('drafts 以外仍會問', $sent.empty? && c.ask)
c.answer('3', 'deny')

puts '== v3.4 上下文'
as = ->(u, sub = nil, mo = 'claude-opus-5-5') { c.event('type' => 'assistant', 'parent_tool_use_id' => sub, 'message' => { 'model' => mo, 'content' => [], 'usage' => u }) }
as.({ 'input_tokens' => 2, 'cache_creation_input_tokens' => 3511, 'cache_read_input_tokens' => 314_680 })
as.({ 'input_tokens' => 9 }, 'sub')
as.({ 'input_tokens' => 0 })
c.event('type' => 'result', 'subtype' => 'success', 'modelUsage' => { 'claude-haiku-5-5' => { 'contextWindow' => 200_000 }, 'claude-opus-5-5' => { 'inputTokens' => 9_999_999, 'contextWindow' => 1_000_000 } })
ok('用量取主對話最後一則，上限取同一個模型', c.context == { 'used' => 318_193, 'window' => 1_000_000 }, c.context)
c.event('type' => 'system', 'subtype' => 'init', 'session_id' => 's1')
ok('重開後保留用量', chat.context == c.context)
$sent.clear; c.compact
ok('壓縮送出 /compact，不附模型狀態', $sent.last.dig('message', 'content') == '/compact' && c.activity == '壓縮上下文中')
c.event('type' => 'system', 'subtype' => 'status', 'status' => 'compacting')
c.event('type' => 'system', 'subtype' => 'status', 'status' => nil, 'compact_result' => 'success')
c.event('type' => 'system', 'subtype' => 'compact_boundary', 'compact_metadata' => { 'pre_tokens' => 26_765, 'post_tokens' => 9312 })
c.event('type' => 'result', 'subtype' => 'success', 'is_error' => false, 'result' => '')
ok('壓縮完成有紀錄、用量待更新', c.messages.last['role'] == 'note' && c.messages.last['text'].include?('已壓縮') && c.context['used'].nil? && !c.running?, c.messages.last)
c.compact
c.event('type' => 'result', 'subtype' => 'success', 'is_error' => false, 'result' => 'Not enough messages to compact.')
ok('沒壓成會說明', c.messages.last['text'].start_with?('沒有壓縮：Not enough'))
c.configure('limits', '60,80'); c.configure('limits', '1,2')
ok('門檻只收固定選項', c.config['limits'] == '60,80')

puts '== v3.4 歷史'
FileUtils.rm_f(Dir[File.join(CH, 'history', '*')])
hist = ->(id, ms) { File.write(File.join(CH, 'history', "#{id}.json"), JSON.generate('folder' => '/a/modraup', 'messages' => ms)) }
hist.('20260101_181048_245', [{ 'role' => 'user', 'text' => '', 'files' => ['a.png'] }, { 'role' => 'user', 'text' => '疊圖位置不對' }])
hist.('20260101_161920_234', [{ 'role' => 'user', 'text' => '', 'files' => ['b.png'] }])
hist.('20260101_100000_000', [{ 'role' => 'user', 'text' => '好' }])
h = chat.history
ok('標題與時間', h.map { |x| [x[:title], x[:time]] } == [['疊圖位置不對', '2026-01-01 18:10'], ['附件：b.png', '2026-01-01 16:19'], ['好', '2026-01-01 10:00']], h)

puts '== v3.4 結構提示'
tower
wt = ScriptRunner::Watch.new
ok('正常時沒有提示', wt.check == '')
b2 = K.floor('B2F'); Sketchup.active_model.entities.drop(b2)
ok('少了樓層群組', wt.check.include?('B2F'), wt.text)
ok('按知道了之後不再提示', wt.dismiss == '' && wt.check(true) == '')
90.times { |i| Build.box(Sketchup.active_model.entities, [i * 3000, 0, 0], [1000, 1000, 1000], 1) }
ok('突然多出大量散面', wt.check.include?('1080 片散面'), wt.text)
Sketchup.active_model.path = '/x/demo_v1_04.osk3d'
ok('換模型重新計算', wt.check == '')

puts '== v3.4 面板'
module UI
  class HtmlDialog
    STYLE_WINDOW = 1
    class << self; attr_accessor :all; end
    self.all = []
    attr_reader :opt, :cb, :js, :open
    def initialize(o) = (@opt = o; @cb = {}; @js = []; self.class.all << self)
    def add_action_callback(n, &b) = @cb[n] = b
    def set_html(_) = nil
    def show = @open = true
    def close = @open = false
    def visible? = @open
    def bring_to_front = nil
    def execute_script(s) = @js << s
  end
  def self.start_timer(_, r = false) = (yield unless r; 1)
  def self.stop_timer(_) = nil
end
Sketchup.reset; g = Build.floor('B1F'); mo = Sketchup.active_model
ScriptRunner.show
d = UI::HtmlDialog.all.last
state = -> { JSON.parse(UI::HtmlDialog.all.last.js.reverse.find { |x| x.start_with?('render(') }[7..-2]) }
it = C.enqueue('要最外層', "MK.guard!\nputs '跑了'")
mo.active_path = [g]
ScriptRunner.send(:refresh)
ok('狀態帶出正在編輯的群組', state.()['model']['editing'] == 'B1F')
d.cb['run_script'].call(nil, JSON.generate('id' => it[:id], 'values' => {}, 'leave' => true))
ok('離開群組並執行', mo.active_path.nil? && state.()['history'][0]['output'] == '跑了', state.()['history'][0])
mo.define_singleton_method(:active_path=) { |_| nil }
mo.instance_variable_set(:@active_path, [g])
it = C.enqueue('要最外層', 'MK.guard!')
d.cb['run_script'].call(nil, JSON.generate('id' => it[:id], 'leave' => true))
ok('離不開群組就不執行', C.find(it[:id]) && state.()['message'].include?('Esc'))
mo.singleton_class.remove_method(:active_path=)
mo.active_path = nil; C.withdraw(it[:id])
mo.selection = [g]
def g.bounds = Struct.new(:min, :max).new(Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(1, 1, 1))
t = ScriptRunner.send(:context)
ok('選取附 ID，最外層標示正確', t.include?("ID #{g.persistent_id}") && t.include?('最外層座標') && !t.include?('所在群組座標'), t)
mo.entities.drop(g)
ok('結構異常會一起告訴 Claude', (t = ScriptRunner.send(:context)) =~ /結構提醒：最外層少了樓層群組.*B1F/, t)
ok('預設沿用原本樣式', d.opt[:style].nil?)
d.cb['toggle_window'].call(nil, '打到一半')
e = UI::HtmlDialog.all.last
e.cb['ready'].call(nil)
ok('改成獨立視窗並帶回輸入文字', !d.open && e.open && e.opt[:style] == 1 && e.js.any? { |x| x == 'restoreText("打到一半")' } && state.()['window'])
puts '== v3.5 試算與錯誤說明'
Sketchup.reset; f = blocks; mo = Sketchup.active_model
$input = nil
n0 = K.faces(f.definition.entities).size
r = script("fl = MK.floor('B1F')\nx = MK.dry('試') { Build.box(fl.definition.entities, [0, 0, 9000], [1000, 1000, 1000], 0.1); MK.faces(fl.definition.entities).size }\nputs x")
ok('dry 帶出結果且一律取消', r[:text] == (n0 + 12).to_s && r[:status] == 'ok' && mo.ops.last == ['試', :abort] && K.faces(f.definition.entities).size == n0, r)
ok('dry 內 raise 為停止', script("MK.dry { raise '不行' }")[:text] == '停止，模型未改：不行')
ok('dry 後可以再開 op，兩者不可巢狀', script("MK.dry { }\nMK.op('a') { }")[:status] == 'ok' && script("MK.op('a') { MK.dry { } }")[:status] == 'error' && script("MK.dry { MK.op('a') { } }")[:status] == 'error')
r = script("MK.op('a') { raise TypeError, 'reference to deleted Entity' }")
ok('已刪除物件的錯誤轉白話並保留原文', r[:status] == 'error' && r[:text].include?('已經不存在的物件') && r[:text].include?('deleted Entity') && r[:text].include?(':1:'), r)
ok('執行期錯誤也轉白話、自訂原因照原文', script("MK.op('a') { raise 'reference to deleted Entity' }")[:text].include?('已經不存在') && script("MK.op('a') { raise '數量不符' }")[:text].end_with?('：數量不符'))
ok('try_op 也轉白話', script("puts MK.try_op('a') { raise ArgumentError, 'Duplicate points in array' }")[:text].include?('點有重複'))

puts '== v3.5 資料與原點'
FileUtils.mkdir_p(File.join(ScriptRunner::BASE, 'data'))
File.write(File.join(ScriptRunner::BASE, 'data', '箱.json'), JSON.generate('version' => '箱_v2', 'a' => [1]))
File.write(File.join(ScriptRunner::BASE, 'data', '壞.json'), '{')
File.write(File.join(ScriptRunner::BASE, '外.json'), '{}')
File.symlink(File.join(ScriptRunner::BASE, '外.json'), File.join(ScriptRunner::BASE, 'data', '捷徑.json'))
r = script("puts MK.data('箱')['a'][0]")
ok('data 讀檔並印版本', r[:text] =~ /版本 箱_v2/ && r[:text].end_with?("\n1"), r)
ok('data 不能離開 data 資料夾', ["../外", '/etc/hosts', '捷徑', '.x', '沒有', '壞'].all? { |x| script("MK.data(#{x.inspect})")[:status] == 'stopped' })
g1 = Geom::Transformation
ok('at_origin?', K.at_origin?(g1.new) && !K.at_origin?(g1.scaled(0.1)) && !K.at_origin?(g1.scaled(1, 1)) && !K.at_origin?(g1.new([0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])))

puts '== v3.5 收集面'
Sketchup.reset; f = Build.floor('B1F'); mo = Sketchup.active_model
Build.box(f.definition.entities, [0, 0, 0], [2000, 1000, 3000], 0.1)
s1 = Build.sub(f, '子'); s1.transformation = Geom::Transformation.new([0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])
Build.box(s1.definition.entities, [1000, 0, 0], [1000, 1000, 1000], 0.1)
s2 = Build.sub(f, '舊'); s2.layer = Sketchup::Named.new('重複_1'); Build.box(s2.definition.entities, [0, 0, 0], [1, 1, 1], 0.1)
s3 = Build.sub(f, '關'); s3.layer = Sketchup::Named.new('關'); s3.layer.visible = false; Build.box(s3.definition.entities, [0, 0, 0], [1, 1, 1], 0.1)
w = K.world_faces(f)
ok('面數與實際面積（m²），略過重複與隱藏', w.size == 24 && (w.sum { |x| x[:area] } - (22 + 6)).abs < 1e-6, [w.size, w.sum { |x| x[:area] }])
sub = w.select { |x| x[:path] == %w[B1F 子] }
o = [5 * 0.0254, 7 * 0.0254]
ok('子群組旋轉後座標正確', (sub.map { |x| x[:lo][0] }.min - o[0] + 1).abs < 1e-6 && (sub.map { |x| x[:hi][1] }.max - o[1] - 2).abs < 1e-6, [sub.map { |x| x[:lo][0] }.min, sub.map { |x| x[:hi][1] }.max])
ok('法線長度為 1、可篩選、深度', w.all? { |x| (Math.sqrt(x[:normal].sum { |v| v * v }) - 1).abs < 1e-9 } && K.world_faces(f) { |x| x[:normal][2].abs > 0.999 }.size == 8 && K.world_faces(f, 1).size == 12 && K.world_faces(f, 4, true).size == 36)

puts '== v3.5 開口環'
t01 = Geom::Transformation.scaled(0.1, 5, 7, 0)
quad = ->(e, a) { Build.face(e, a, 0.1) }
wall = lambda do |e, x0, y0, x1, y1, z0 = 0, z1 = 3000|
  quad.(e, [[x0, y0, z0], [x1, y1, z0], [x1, y1, z1], [x0, y0, z1]])
end
Sketchup.reset; f = Build.floor('B1F'); e = f.definition.entities
wall.(e, 0, 0, 4000, 0); wall.(e, 4000, 0, 4000, 2000); wall.(e, 4000, 2000, 0, 2000); wall.(e, 0, 2000, 0, 0)
r = K.border_loops(K.faces(e), t01)
ok('四面牆：上下兩個水平環各 8 m²', r[:loops].size == 2 && r[:loops].all? { |l| l[:flat] && l[:level] && (l[:area] - 8).abs < 1e-6 } && r[:open].empty? && r[:loops].map { |l| l[:z].round(3) }.sort == [0, 3], r)
Sketchup.reset; f = Build.floor('B1F'); e = f.definition.entities
wall.(e, 0, 0, 2000, 0); wall.(e, 2000, 0, 4000, 0); wall.(e, 4000, 0, 4000, 2000); wall.(e, 4000, 2000, 0, 2000); wall.(e, 0, 2000, 0, 0)
quad.(e, [[0, 0, 3000], [4000, 0, 3000], [4000, 2000, 3000], [0, 2000, 3000]])
r = K.border_loops(K.faces(e), t01)
ok('T 形接點兩側抵銷，只剩底部', r[:loops].size == 1 && r[:loops][0][:z].abs < 1e-9 && (r[:loops][0][:area] - 8).abs < 1e-6 && r[:open].empty?, r)
Sketchup.reset; f = Build.floor('B1F'); e = f.definition.entities
[[0, 0], [4000, 2000]].each { |x, y| wall.(e, x, y, x + 4000, y); wall.(e, x + 4000, y, x + 4000, y + 2000); wall.(e, x + 4000, y + 2000, x, y + 2000); wall.(e, x, y + 2000, x, y) }
r = K.border_loops(K.faces(e), t01)
ok('角碰角的兩圈牆分成各自的環', r[:loops].size == 4 && r[:loops].all? { |l| l[:level] && (l[:area] - 8).abs < 1e-6 }, r[:loops].map { |l| [l[:area], l[:level]] })
Sketchup.reset; f = Build.floor('B1F'); e = f.definition.entities
quad.(e, [[0, 0, 0], [1000, 0, 0], [1000, 1000, 0]]); quad.(e, [[0, 0, 0], [1000, 1000, 0], [0, 1000, 500]])
r = K.border_loops(K.faces(e), t01)
ok('不在同一平面會標示', r[:loops].size == 1 && !r[:loops][0][:flat], r)
r = script("fl = MK.floor('B1F')\nMK.dry { l = MK.border_loops(MK.faces(fl.definition.entities), fl.transformation)[:loops]\nputs fl.definition.entities.add_face(l[0][:pts]).class }")
ok('環的點可直接拿來補面', r[:text] == 'Sketchup::Face', r)

puts '== v3.5 重建面'
Sketchup.reset; f = Build.floor('B1F'); e = f.definition.entities; mo = Sketchup.active_model
Build.box(e, [0, 0, 0], [1000, 1000, 1000], 0.1, '0,204,204')
Build.face(e, [[0, 1000, 0], [1000, 1000, 0], [1000, 0, 0]], 0.1)
fs = K.faces(e)
fs.first(4).each { |x| x.layer = mo.layers.add('板') }
sig = ->(l) { l.map { |x| [x.area.round(6), K.name(x.material || Sketchup::Named.new('無')), x.normal.z.round(3), x.layer.name] }.sort }
r = nil
K.begin_run(nil)
K.op('重建') { g = e.add_group; r = K.rebuild(fs, g, f.transformation); $g = g }
ok('面積、重複面與差額', r[:made] == 12 && (r[:area] - 6).abs < 1e-6 && (r[:source] - 6.5).abs < 1e-6 && (r[:dup] - 0.5).abs < 1e-6 && r[:overlap].abs < 1e-6 && r[:failed].empty? && r[:loose].zero?, r)
ok('朝向、材質、圖層照來源，原面不動', sig.(K.faces($g.definition.entities)) == sig.(fs.first(12)) && fs.all?(&:valid?), [sig.(K.faces($g.definition.entities)), sig.(fs.first(12))])
ok('rebuild、set_layer 只能放在 op 裡', script("MK.rebuild([], nil)")[:text].include?('要放在 MK.op') && script("MK.set_layer([], 'a')")[:text].include?('要放在 MK.op'))

puts '== v3.5 依材質移圖層'
Sketchup.reset; f = Build.floor('B1F'); e = f.definition.entities; mo = Sketchup.active_model
Build.box(e, [0, 0, 0], [1000, 1000, 1000], 0.1, '0,204,204'); Build.box(e, [5000, 0, 0], [1000, 1000, 1000], 0.1, '9,9,9')
g = Build.sub(f, '槽'); Build.box(g.definition.entities, [0, 0, 0], [500, 500, 500], 0.1, '0,204,204')
r = K.by_material([f], '0, 204, 204')
ok('依顏色找面與群組', r[:faces].size == 12 && r[:groups] == [g] && r[:edges].empty?, r.transform_values(&:size))
K.op('移') { $n1 = K.set_layer(r[:faces] + r[:groups], 'BIM_線槽', true) }
ok('面、邊、群組都移到圖層並關閉', $n1 == 12 + 18 + 1 && r[:faces].all? { |x| x.layer.name == 'BIM_線槽' } && !mo.layers['BIM_線槽'].visible? && K.faces(e).count { |x| x.layer.name == 'BIM_線槽' } == 12, $n1)
ok('標示會修改', 'MK.set_layer(a, b)' =~ C::MODIFY && 'MK.rebuild(a, b)' =~ C::MODIFY && 'MK.world_faces(a)' !~ C::MODIFY && 'MK.data(a)' !~ C::MODIFY)

puts '== v3.5 更新疊圖元件'
def UI.openpanel(*a) = ($opened = a; $pick)
DF = Sketchup::Definitions
over = lambda do |old: true|
  Sketchup.reset; Build.floor('B1F'); DF.cache = nil
  m = Sketchup.active_model
  body = ->(d) { m.layers.add('設備'); Build.box(d.entities, [0, 0, 0], [1000, 1000, 1000], 1) }
  DF.files = { '電氣_v1_00.osk3d' => body, '電氣_v1_01.osk3d' => body, '空_v1.osk3d' => ->(_) {} }
  if old
    m.layers.add('設備')
    i = m.entities.add_instance(m.definitions.load('/x/電氣_v1_00.osk3d'), Geom::Transformation.scaled(1, 30, 40, 0))
    i.layer = m.layers.add('電氣')
  end
  m
end
file = ->(n) { File.join(ENV['HOME'], n).tap { |x| File.write(x, 'x') } }
pick = ->(n, yes = 6) { $pick = file.(n); menu(:overlay, nil, yes) }
mo = over.()
b = pick.('電氣_v1_01.osk3d', 7)
ok('按「否」：只試算，模型不變', b.size == 1 && b[0].include?('電氣_v1_01') && b[0].include?('移到關閉的圖層') && mo.entities.length == 2 && mo.ops.last == ['匯入/更新 疊圖 試算', :abort] && mo.definitions.to_a.size == 1, [b, mo.ops])
b = pick.('電氣_v1_01.osk3d')
is = mo.entities.to_a.grep(Sketchup::ComponentInstance)
ok('按「是」：新元件在原點，舊元件保留在關閉圖層', is.size == 2 && is[0].layer.name == '停用_疊圖舊版' && !is[0].layer.visible? && K.at_origin?(is[1].transformation) && is[1].layer.name == '電氣' && b[1].include?('放在原點'), [b, is.map { |x| x.layer.name }])
b = pick.('電氣_v1_00.osk3d')
ok('再更新一次仍只有一個使用中', b[1].include?('該圖層共 2 個') && mo.entities.to_a.grep(Sketchup::ComponentInstance).count { |x| x.layer.name == '電氣' } == 1, b)
mo = over.(old: false)
ok('原本沒有就直接放入', pick.('電氣_v1_00.osk3d')[1].include?('第一次匯入'))
mo = over.(); DF.cache = File.join(ENV['HOME'], '電氣_v1_00.osk3d')
ok('ModraUp 傳回記憶中的舊版時改讀副本', pick.('電氣_v1_00.osk3d')[1].include?('新元件'))
mo = over.(); DF.cache = :dead
b = pick.('電氣_v1_01.osk3d')
ok('試算取消後拿到失效元件時改讀副本', b.size == 2 && b[1].include?('放在原點') && mo.entities.length == 3, b)
mo = over.(); DF.cache = :always
b = pick.('電氣_v1_00.osk3d')
ok('怎麼讀都是舊內容就停止', b.size == 1 && b[0].include?('內容可能沒有變') && mo.entities.length == 2, b)
mo = over.()
DF.files['電氣_v1_01.osk3d'] = ->(d) { mo.layers.add('設備#1'); Build.box(d.entities, [0, 0, 0], [9, 9, 9], 1) }
b = pick.('電氣_v1_01.osk3d')
ok('圖層沒有合併就停止', b.size == 1 && b[0].include?('圖層沒有合併') && mo.layers['設備#1'].nil?, b)
mo = over.()
ok('空檔、非模型檔、取消選檔', pick.('空_v1.osk3d')[0].include?('是空的') && pick.('a.txt')[0].include?('請選') && ($pick = nil; menu(:overlay, nil).empty?))
mo.entities.add_instance(mo.definitions.to_a[0], Geom::Transformation.new)
ok('舊元件有兩個就停止', pick.('電氣_v1_01.osk3d')[0].include?('應為 0 或 1 個'))
puts '== v3.6 試算 → 同意並正式執行'
SR = ScriptRunner
panel = SR.instance_variable_get(:@chat)
SR.instance_variable_set(:@chat, c = chat)
c.reset
msg = -> { SR.instance_variable_get(:@message).to_s }
TR = "# 檔名：補柱.rb\n# 模式：試算\n# 參數：數量=2\nm = Sketchup.active_model\nn = MK.param('數量').to_i\nMK.op('補柱') { n.times { m.entities.add_group } }\nputs \"\#{MK.dry? ? '試' : '正'} \#{m.entities.length}\""
go = ->(src) { c.accept("說明\n```ruby\n#{src}\n```"); c.messages.last['script'] }
cardof = -> { c.messages.reverse.find { |m| m['script'] }['script'] }
Sketchup.reset; Build.floor('B1F'); mo = Sketchup.active_model
s = go.(TR)
ok('卡片標示試算', s['trial'] && s['mode'] == 'modify' && !C.item(C.find(s['id'])[:path]).nil?)
SR.send(:execute, s['id'], { '數量' => '3' })
ok('試算看得到結果，模型不變', s['status'] == 'ok' && s['phase'] == 'trial' && c.messages.any? { |m| m['role'] == 'result' && m['text'].include?('試 4') } && mo.entities.length == 1 && mo.ops == [['試算', :abort]], [s, mo.ops])
ok('試算結果有告訴 Claude 不用重貼', ($sent + c.instance_variable_get(:@queue)).to_s.include?('不要重貼卡片'))
j = JSON.parse(File.read(Dir[File.join(ENV['HOME'], 'Documents/modraup/log/*補柱*.json')].max))
ok('紀錄寫明是試算', j['phase'] == 'trial' && j['output'].start_with?('〔試算〕'), j)
ok('試算不算未存檔的修改', SR.send(:unsaved).zero?)
id = s['id']
ok('有正式執行的資格，參數是試算時的', C.trials[id] == { :model => 'demo_v1_03.osk3d', :values => { '數量' => '3' }, :ok => true, :steps => 1 }, C.trials)
mo.path = '/x/demo_v1_04.osk3d'
SR.send(:approve, id)
ok('換了模型不能正式執行', !C.trials[id][:ok] && msg.call.include?('重新試算') && mo.entities.length == 1 && C.waiting.none? { |x| x[:name].start_with?('補柱') }, msg.call)
mo.path = '/x/demo_v1_03.osk3d'
SR.send(:approve, id)
s = cardof.call
ok('同意後正式修改，用同一組參數', s['status'] == 'ok' && s['phase'] == 'real' && mo.entities.length == 4 && mo.ops.last == ['補柱', :commit] && c.messages.last(3).any? { |m| m['text'].include?('正 4') }, [s, mo.ops])
SR.send(:approve, id); SR.send(:approve, s['id'])
ok('同一次試算只能用一次', mo.entities.length == 4 && msg.call.include?('重新試算'))
SR.send(:rerun, 'id' => s['id'], 'values' => { '數量' => '1' })
s = cardof.call
ok('再跑一次是重新試算', s['phase'] == 'trial' && mo.entities.length == 4 && C.trials[s['id']][:values] == { '數量' => '1' })
C.run(s['id'], {}, true)
it = C.enqueue('補柱', TR)
r = C.run(it[:id], {}, true)
ok('沒有經過同意，要求正式執行也只會試算', r[:phase] == 'trial' && mo.entities.length == 4)
id = it[:id]
script("MK.op('別的') { Sketchup.active_model.entities.add_group }")
ok('模型被其他腳本改過，試算失效', C.trials.empty?)
r = script("# 模式：試算\nm = Sketchup.active_model\nm.entities.add_group\nMK.op('a') { m.entities.add_group }\nputs m.entities.length")
ok('漏包在 op 外的修改也會還原', r[:text].end_with?('7') && mo.entities.length == 5, r)
C.instance_variable_get(:@trials).clear
r = script("# 模式：試算\nMK.op('a') { raise '數量不符' }")
ok('試算停止就沒有正式執行的資格', r[:status] == 'stopped' && r[:text].include?('模型未改') && C.trials.empty?, r)
r = script("# 模式：試算\nm = Sketchup.active_model\nm.start_operation('x')\nm.entities.add_group\nm.commit_operation")
ok('試算腳本不能自己提交', r[:status] == 'error' && r[:text].include?('MK.op') && mo.entities.length == 5, r)
ok('試算腳本不用 MK.dry；一般 op 不受影響', script("# 模式：試算\nMK.dry { MK.rebuild([], 1) }")[:text].include?('不要再用 MK.dry') && script("MK.op('b') { }")[:status] == 'ok' && mo.ops.last == ['b', :commit])
ok('唯讀腳本寫了模式也不會變成試算', !C.needs(['# 模式：試算'], 'puts 1')[:trial])
la = mo.layers.add('板'); 
r = script("# 模式：試算\nMK.op('a') { MK.set_layer([Sketchup.active_model.entities.to_a[0]], '板', true) }")
ok('試算關掉的圖層會打開回來', r[:status] == 'ok' && la.visible?, r)
C.instance_variable_get(:@trials).clear
def mo.abort_operation = (super; entities.add_group)
r = script("# 模式：試算\nMK.op('a') { }")
ok('取消後沒有回到原樣要報錯', r[:status] == 'error' && r[:text].include?('沒有回到原樣') && C.trials.empty?, r)
Sketchup.reset; Build.floor('B1F'); mo = Sketchup.active_model
File.write(File.join(DR, '補.rb'), TR)
c.accept('〔腳本卡：drafts/補.rb〕')
SR.send(:execute, cardof.call['id'])
File.write(File.join(DR, '補.rb'), TR + "\n# 改過")
SR.send(:approve, cardof.call['id'])
ok('drafts 改過就要重新試算', msg.call.include?('試算後改過') && mo.entities.length == 1, msg.call)
it = C.enqueue('外部', TR); SR.send(:execute, it[:id])
ok('queue 資料夾的腳本也能從紀錄同意', C.history.first[:id] == it[:id] && (SR.send(:approve, it[:id]); mo.entities.length == 3), mo.entities.length)

puts '== v3.6 存檔'
def mo.modified? = !!@dirty
def mo.save(pa) = (File.write(pa, 'x'); File.utime(Time.now + 5, Time.now + 5, pa); $saved = pa; @dirty = false; true)
mo.instance_variable_set(:@dirty, true)
mo.path = File.join(ENV['HOME'], 'demo_v1_09.osk3d'); File.write(mo.path, 'o')
2.times { SR.send(:execute, C.enqueue('改', "MK.op('a') { }")[:id]) }
SR.send(:execute, C.enqueue('讀', 'puts 1')[:id])
ok('只計算成功的修改', SR.send(:unsaved) == 2, SR.send(:unsaved))
sv = ->(n) { begin; SR.send(:save_model, n); 'ok'; rescue StandardError => e; e.message; end }
ok('檔名和確認時不同就不存', sv.('demo_v1_08.osk3d').include?('沒有存檔') && $saved.nil?)
ok('存檔成功、歸零並留下紀錄', sv.('demo_v1_09.osk3d') == 'ok' && $saved == mo.path && SR.send(:unsaved).zero? && c.messages.last['text'] == '已存檔：demo_v1_09.osk3d')
def mo.save(_) = true
ok('檔案沒有更新要說明', sv.('demo_v1_09.osk3d').include?('沒有確認到'), sv.('demo_v1_09.osk3d'))
mo.path = ''
ok('沒有檔名不能存', sv.('').include?('另存新檔'))

puts '== v3.6 提問後留下回覆'
c.start('x') unless c.running?
qs = [{ 'question' => '舊柱怎麼處理？', 'options' => [{ 'label' => '移圖層' }] }, { 'question' => '哪一層？' }]
askq = ->(id, tool, input) { c.permission(id, 'subtype' => 'can_use_tool', 'tool_name' => tool, 'input' => input) }
askq.('q1', 'AskUserQuestion', 'questions' => qs)
$sent.clear
c.answer('q1', 'allow', { '舊柱怎麼處理？' => '放進資料夾', '哪一層？' => '3FL' })
m = c.messages.last
ok('題目和自己打的回覆都留在對話', m['role'] == 'answer' && m['qa'] == [['舊柱怎麼處理？', '放進資料夾'], ['哪一層？', '3FL']] && $sent.last.to_s.include?('放進資料夾'), m)
ok('重開面板還在', chat.messages.last == m)
askq.('q2', 'AskUserQuestion', 'questions' => qs[0, 1]); c.answer('q2', 'deny')
ok('不回答也有紀錄', c.messages.last['qa'] == [['舊柱怎麼處理？', '（不回答）']])
askq.('q3', 'ExitPlanMode', 'plan' => 'x'); c.answer('q3', 'deny', nil, '先做 B1F')
ok('退回計畫的說明有紀錄', c.messages.last['qa'][0][1] == '不同意：先做 B1F')
n = c.messages.size
askq.('q4', 'Bash', 'command' => 'ls'); c.answer('q4', 'allow')
ok('一般允許不洗版', c.messages.size == n)
SR.instance_variable_set(:@chat, panel)

puts '== v3.6 關閉圖層說明'
Sketchup.reset; f = Build.floor('3FL'); mo = Sketchup.active_model
f.layer = mo.layers.add('03FL'); f.layer.visible = false
Build.box(f.definition.entities, [0, 0, 0], [1000, 1000, 1000], 0.1); K.faces(f.definition.entities).first(4).each { |x| x.layer = f.layer }
g = Build.sub(f, '舊柱'); g.layer = mo.layers.add('舊柱面'); g.layer.visible = false; Build.box(g.definition.entities, [0, 0, 0], [1, 1, 1], 0.1)
r = script("f = MK.floor('3FL')\n2.times { puts MK.world_faces(f).size }\nputs MK.world_faces(f, 4, true).size")
ok('樓層自己的圖層關閉照樣收；其他關閉圖層略過並只說一次', r[:text].lines.map(&:chomp) == ['3FL：已略過關閉圖層的面 0 片、群組 1 個（圖層 舊柱面）；要包含請用 MK.world_faces(群組, 深度, true)', '12', '12', '24'], r[:text])

r = script("f = MK.floor('3FL')\nx = MK.faces(f.definition.entities)[0]\nMK.op('a') { puts MK.set_layer(x, '單片') }\nputs MK.layer(x)")
ok('set_layer 可以只給一個物件', r[:text] == "4\n單片", r)

puts '== v3.6 匯入/更新 疊圖'
mo = over.(old: false); mo.path = '/x/demo_v1_04.osk3d'
b = pick.('電氣_v1_00.osk3d', 7)
ok('第一行是模型檔名，寫明第一次匯入並提醒', b[0].lines[2].chomp == '模型：demo_v1_04.osk3d' && b[0].include?('第一次匯入') && b[0].include?('可能開錯模型') && !b[0].include?('重疊'), b)
ok('紀錄檔名沒有斜線', Dir[File.join(ENV['HOME'], 'Documents/modraup/log/*匯入更新疊圖_試算.json')].any?)
DF.files['demo_v1_05.osk3d'] = ->(d) { %w[B1F 2FL].each { |n| x = d.entities.put(Sketchup::Group.new(Sketchup::Definition.new(n))); x.name = n } }
b = pick.('demo_v1_05.osk3d', 7)
ok('匯入結構檔會警告重疊', b[0].include?('會和現有結構重疊') && b[0].include?('樓層 B1F；'), b)
mo = over.()
b = pick.('電氣_v1_01.osk3d', 7)
ok('更新時寫明換掉舊的，沒有警告', b[0].include?('更新：換掉舊的「電氣」') && !b[0].include?('注意：'), b)
puts '== v3.6.1 功能總覽'
H = ScriptRunner::Hub
ids = H.items.flat_map { |g| g[:rows].map(&:first) }
ok('列出面板與全部選單指令，沒有圖層功能', ids.include?('panel') && ScriptRunner::Tools::LIST.keys.all? { |k| ids.include?("tool:#{k}") } && ids.none? { |x| x.include?('layer') }, ids)
ok('每個功能都有說明', H.items.all? { |g| g[:rows].all? { |r| r.size == 3 && r.none?(&:empty?) } })
mo = over.(old: false); $pick = file.('電氣_v1_00.osk3d'); $box.clear; $yes = 7
H.run('tool:overlay')
ok('從總覽執行一樣先試算、要確認', $box.size == 1 && $box[0].include?('要照這個結果修改模型嗎') && mo.entities.length == 1, $box)
ok('狀態與檢查直接回傳文字', H.run('status').include?('v3.12.0') && H.run('check').include?('外掛版本：3.12.0'))
ok('不在清單上的不執行', (H.run('tool:x') rescue $!.message).include?('沒有這個功能'))
C.waiting.each { |x| C.withdraw(x[:id]) }
ok('沒有腳本時說明', H.run('next') == '沒有待執行的腳本')
class UI::Command; attr_accessor :tooltip, :status_bar_text, :small_icon, :large_icon; def initialize(n, &b) = (@b = b); def call = @b.call; end
class UI::Toolbar; class << self; attr_accessor :all; end; self.all = []; attr_reader :items, :shown; def initialize(n) = (@items = []; self.class.all << self); def add_item(c) = @items << c; def get_last_state = -1; def show = @shown = true; def restore = @shown = :r; end
TB_NEVER_SHOWN = -1
H.toolbar
ba = UI::Toolbar.all[0]
ok('工具列一個圖示，圖檔存在', UI::Toolbar.all.size == 1 && ba.items.size == 1 && ba.shown == true && File.file?(ba.items[0].small_icon))
class UI::HtmlDialog; attr_reader :cb, :js, :html; def initialize(*, **) = (@cb = {}; @js = []; ($dlg ||= []) << self); def add_action_callback(n, &b) = @cb[n] = b; def set_html(h) = @html = h; def show = @v = true; def visible? = !!@v; def bring_to_front = @front = true; def execute_script(s) = @js << s; end
def UI.start_timer(_, _r = false) = yield
ba.items[0].call; di = $dlg.last
di.cb['ready'].call(nil); di.cb['go'].call(nil, 'status'); di.cb['go'].call(nil, 'tool:x')
ok('點圖示開總覽，結果顯示在視窗下方', di.html.include?('Claude 功能總覽') && di.js[0].start_with?('list([{') && di.js[1] =~ /say\(.*,false\)/ && di.js[2] =~ /say\(.*,true\)/, di.js)
ba.items[0].call
ok('再點一次不會開第二個', $dlg.size == 1)

puts '== v3.6.2 刪虛線（合併自面板內的對話）'
hid = lambda do |thin = nil|
  Sketchup.reset; f = Build.floor('2FL'); e = f.definition.entities
  Build.box(e, [0, 0, 0], [2000, 1000, 500], 0.1); Sketchup::Entities.thin = thin
  e.to_a.grep(Sketchup::Edge).each { |x| x.soft = true if x.faces.size == 2 && x.faces[0].normal % x.faces[1].normal > 0.99 }
  f
end
f = hid.(); e = f.definition.entities
HI = "f = MK.floor('2FL')\nr = MK.merge_hidden(f.definition.entities, MK.scale(f.transformation))\nputs MK.hidden_text(r)"
r = script("# 模式：試算\n#{HI}")
ok('試算只分類', r[:status] == 'ok' && r[:text].include?('可刪 6') && r[:text].include?('試算只分類') && K.faces(e).size == 12, r)
a0 = K.area(K.faces(e)); r = script(HI)
ok('6 條虛線刪掉，面積不變', r[:status] == 'ok' && K.faces(e).size == 6 && (K.area(K.faces(e)) - a0).abs < 1e-6 && r[:text].include?('跳過 0 條'), r)
f = hid.(1e9); e = f.definition.entities; a0 = K.area(K.faces(e)); r = script(HI)
ok('兩片都被丟掉時照外框補回', K.faces(e).size == 6 && (K.area(K.faces(e)) - a0).abs < 1e-6 && r[:text].include?('自己補 6'), r)
ok('不能包在 op 裡', script("MK.op('a') { MK.merge_hidden(nil) }")[:text].include?('自己分步提交'))

puts '== v3.7 依群組分面與平面索引'
Sketchup.reset; f = Build.floor('B1F'); e = f.definition.entities; mo = Sketchup.active_model
Build.box(e, [0, 0, 0], [800, 800, 3000], 0.1); Build.box(e, [9000, 0, 0], [800, 800, 3000], 0.1)
g = Build.sub(f, '柱A'); Build.box(g.definition.entities, [20000, 0, 0], [800, 800, 3000], 0.1); Build.box(g.definition.entities, [22000, 0, 0], [800, 800, 3000], 0.1)
g2 = Build.sub(f, '柱B', g.definition); g2.transformation = Geom::Transformation.scaled(1, 0, 5000, 0)
r = K.containers(f)
ok('散面依相連、群組依實例分開', r.map { |x| [x[:name], x[:loose], x[:faces].size] } == [['B1F', true, 12], ['B1F', true, 12], ['柱A', false, 24], ['柱B', false, 24]] && r[2][:inst] == g, r.map { |x| [x[:name], x[:loose], x[:faces].size] })
ok('範圍與面積是實際公尺，可直接分類', r[0][:size].zip([0.8, 0.8, 3]).all? { |a, b| (a - b).abs < 1e-6 } && K.classify(r[0][:size]) == '柱' && (r[0][:area] - 10.88).abs < 1e-6 && (r[3][:lo][1] - r[2][:lo][1] - 5000 * 0.1 * 0.0254).abs < 1e-6, r[0])
ok('可篩選', K.containers(f) { |x| x[:normal][2] > 0.9 }.map { |x| x[:faces].size } == [2, 2, 4, 4])
rnd = Random.new(1)
it = 300.times.map { |i| a = [rnd.rand(-60.0..60), rnd.rand(-60.0..60)]; { :i => i, :lo => a, :hi => [a[0] + rnd.rand(20.0), a[1] + rnd.rand(3.0)] } }
ix = K.rect_index(it)
slow = ->(lo, hi, gp) { it.select { |x| x[:lo][0] <= hi[0] + gp && x[:hi][0] >= lo[0] - gp && x[:lo][1] <= hi[1] + gp && x[:hi][1] >= lo[1] - gp } }
ok('索引和逐一比對結果相同', 100.times.all? { a = [rnd.rand(-70.0..70), rnd.rand(-70.0..70)]; b = [a[0] + 4, a[1] + 9]; ix.near(a, b, 0.5) == slow.(a, b, 0.5) } && ix.near([500, 500], [501, 501]).empty?)

puts '== v3.7 圖層還原、資料夾、標記、方塊'
Sketchup.reset; f = Build.floor('B1F'); e = f.definition.entities; mo = Sketchup.active_model
la = mo.layers.add('原A'); Build.box(e, [0, 0, 0], [1000, 1000, 1000], 0.1); fs = K.faces(e); fs.each { |x| x.layer = la }
SL = "fs = MK.faces(MK.floor('B1F').definition.entities)\n"
r = script("# 模式：試算\n#{SL}MK.op('移') { MK.set_layer(fs, '舊', true, folder: '舊柱面') }")
ok('試算不留下資料夾', r[:status] == 'ok' && mo.layers.folders.none? { |x| x.name == '舊柱面' } && fs.all? { |x| x.layer == la }, r)
r = script("#{SL}2.times { MK.op('移') { puts MK.set_layer(fs, '舊', true, folder: '舊柱面') } }")
ok('放進資料夾，重跑不重建', r[:text] == "30\n0" && mo.layers.folders.count { |x| x.name == '舊柱面' } == 1 && mo.layers['舊'].folder.name == '舊柱面', r)
top = -> { mo.layers.folders.map(&:name).count('舊柱面') }
mv = ->(n, fd, t = '') { script("#{t}#{SL}MK.op('移') { puts MK.set_layer(fs, '#{n}', true, folder: '#{fd}') }") }
up = mo.layers.add_folder('B2F上層'); mid = up.add_folder('中層'); deep = mid.add_folder('深層'); nf = mo.layers.folders.size
r = mv.('舊2', '中層'); r2 = mv.('舊3', '深層')
ok('子資料夾也找得到，用原本那個，不重建', r[:status] == 'ok' && r2[:status] == 'ok' && mo.layers['舊2'].folder == mid && mo.layers['舊3'].folder == deep && !mid.folders.empty? && mo.layers.folders.none? { |x| %w[中層 深層].include?(x.name) }, [r, r2])
r = mv.('舊4', '全新的'); ok('都沒有才在最外層新增', r[:status] == 'ok' && mo.layers.folders.count { |x| x.name == '全新的' } == 1 && mo.layers['舊4'].folder.name == '全新的', r)
up.add_folder('舊柱面'); was = fs.map(&:layer)
[['正式', ''], ['試算', "# 模式：試算\n"]].each do |n, t|
  r = mv.('舊5', '舊柱面', t)
  ok("同名兩個就停止並列出位置，不自己挑（#{n}）", r[:status] == 'stopped' && r[:text].include?('有 2 個') && r[:text].include?('B2F上層／舊柱面') && fs.map(&:layer) == was && mo.layers['舊5'].nil? && top.() == 1, r)
end
up.instance_variable_get(:@subs).pop
script("#{SL}MK.op('備') { MK.set_layer(fs, '舊', true) }"); fs.each { |x| x.set_attribute('MK', K::WAS, '原A'); x.edges.each { |q| q.set_attribute('MK', K::WAS, 'Layer0') } }
mo.layers.add('Layer0') unless mo.layers['Layer0']
lz = mo.layers['Layer0']; mo.layers.drop('原A')
r = script("#{SL}MK.op('回') { MK.restore_layer(fs) }")
ok('原圖層不存在就停止，全部不動', r[:status] == 'stopped' && r[:text].include?('「原A」已經不存在') && e.to_a.all? { |x| x.layer.name == '舊' }, r)
mo.layers.instance_variable_get(:@h)['原A'] = la
r = script("#{SL}MK.op('回') { puts MK.restore_layer(fs) }")
ok('面和邊都回到原圖層', r[:text] == '30' && fs.all? { |x| x.layer == la } && e.to_a.grep(Sketchup::Edge).all? { |x| x.layer == lz }, r)
ok('移回後沒有紀錄', script("#{SL}MK.op('回') { MK.restore_layer(fs) }")[:text].include?('沒有原圖層的紀錄'))
f.transformation = Geom::Transformation.new([0, 0.1, 0, 0, -0.1, 0, 0, 0, 0, 0, 0.1, 0, 50, 70, 0, 1])
r = script("fl = MK.floor('B1F')\nMK.op('柱') { g = fl.definition.entities.add_group\nMK.box(g, [1, 2, 0], [1.8, 2.6, 3], fl.transformation)\ng.name = '新柱'\nMK.mark(g, 'DWG柱位') }\nx = MK.marked(fl, 'DWG柱位')\nputs x.size, MK.marked(fl, '別的').size, MK.marked([fl]).size")
g = e.to_a.grep(Sketchup::Group).last
c1 = K.containers(f).find { |x| x[:name] == '新柱' }
ok('方塊在旋轉縮放的樓層裡位置正確', r[:status] == 'ok' && c1[:faces].size == 6 && c1[:lo].zip([1, 2, 0]).all? { |a, b| (a - b).abs < 1e-6 } && c1[:hi].zip([1.8, 2.6, 3]).all? { |a, b| (a - b).abs < 1e-6 }, [r, c1 && c1[:lo], c1 && c1[:hi]])
mid = [1.4, 2.3, 1.5]
ok('法線全部朝外', c1[:faces].all? { |x| (0..2).sum { |i| x[:normal][i] * ((x[:lo][i] + x[:hi][i]) / 2 - mid[i]) } > 0 })
ok('標記可找回', r[:text] == "1\n0\n1", r)
ok('都要放在 op 裡，尺寸不對會停', %w[MK.mark(1,2) MK.restore_layer(1) MK.box(1,2,3)].all? { |x| script(x)[:text].include?('要放在 MK.op') } && script("MK.op('a') { MK.box(nil, [0, 0, 0], [1, 1, 0]) }")[:text].include?('尺寸不對'))

puts '== v3.7 分段執行'
tower; mo = Sketchup.active_model
ST = "MK.guard!\nn = 0\nMK.each_step(MK.floors) { |fl| n += 1; puts MK.name(fl) }\nMK.last_step { puts \"合計 \#{n}\" }"
r = script(ST)
ok('不分批時一次做完，總計在最後', r[:status] == 'ok' && r[:text].lines.map(&:chomp) == %w[FS B2F B1F GL 1FL 2FL 10FL RF1 RF] + ['合計 9'], r)
paced = lambda do |src, real = false, &blk|
  i = C.enqueue('分段', src)[:id]; r = C.run(i, {}, real, true); k = 0
  while r[:status] == 'running' && (k += 1) < 50
    blk.call(k) if blk
    r = C.advance(0)
  end
  r.merge(:id => i, :n => k)
end
pr = []
r = paced.(ST) { |k| pr << C.progress; ok('分段之間仍算忙碌，不能跑別支', C.busy? && script('puts 1')[:text].include?('已有腳本')) if k == 1 }
ok('分批執行結果相同，進度逐段增加', r[:status] == 'ok' && r[:text].end_with?('合計 9') && !C.busy? && C.progress.nil? && pr.map { |x| x[:done] } == (0..9).to_a && pr[1][:name] == 'B2F' && pr[2][:text] == "FS\nB2F", [r, pr])
C.waiting.each { |x| C.withdraw(x[:id]) }
MD = "MK.each_step(MK.floors.first(4)) { |fl| MK.op('改') { fl.definition.entities.add_group } }\nMK.last_step { puts '做完' }"
cnt = -> { K.floors.sum { |x| x.definition.entities.length } }
r = paced.(MD) { |k| C.halt if k == 3 }
ok('按停止：完成的段保留，不執行總計', r[:status] == 'stopped' && r[:text].include?('前面完成的 2 步保留') && r[:text].include?('完成 2／4 段') && !r[:text].include?('做完') && cnt.call == 2 && !C.busy?, r)
ops = mo.ops.size
r = paced.("# 模式：試算\n#{MD}")
ok('試算每段各自取消，成功後可正式執行', r[:phase] == 'trial' && r[:status] == 'ok' && cnt.call == 2 && mo.ops.drop(ops).all? { |x| x == ['試算', :abort] } && C.trials.key?(r[:id]), [r, mo.ops.drop(ops)])
r = paced.("# 模式：試算\n#{MD}") { |k| C.halt if k == 2 }
ok('試算中途停止沒有正式執行資格', r[:status] == 'stopped' && r[:text].include?('模型未改') && !C.trials.key?(r[:id]) && cnt.call == 2, r)
{ '改過模型' => ['模型被改過', -> { mo.entities.add_group }], '換了模型' => ['換了模型', -> { mo.path = '/x/demo_v1_99.osk3d' }], '進入群組' => ['群組編輯', -> { mo.active_path = [1] }] }.each do |n, (t, act)|
  r = paced.(MD) { |k| act.call if k == 2 }
  ok("途中#{n}就停止", r[:status] == 'stopped' && r[:text].include?(t) && r[:n] == 2, r)
  mo.path = '/x/demo_v1_03.osk3d'; mo.active_path = nil
end
r = paced.("MK.each_step([1, 2, 3]) { |x| raise ArgumentError, 'Duplicate points' if x == 2; puts x }")
ok('某段出錯就停在那段', r[:status] == 'error' && r[:text].include?('點有重複') && r[:text].start_with?("1\n") && !C.busy?, r)
ok('each_step 後直接印結果或改模型會說明', ["puts 1", "MK.op('a') { }", "puts MK.try_op('a') { }", "MK.dry { }"].all? { |x| script("MK.each_step([1]) { }\n#{x}")[:text].include?('移到 MK.last_step') })
ok('不能巢狀', script("MK.each_step([1]) { MK.each_step([2]) { } }")[:text].include?('最外層') && script("MK.op('a') { MK.each_step([1]) { } }")[:status] == 'error')
ok('空清單仍執行總計；exit 不再往下', script("MK.each_step([]) { }\nMK.last_step { puts '無' }")[:text] == '無' && !script("MK.each_step([1, 2]) { |x| puts x; exit }")[:text].include?('2'))
C.waiting.each { |x| C.withdraw(x[:id]) }

puts '== v3.7 面板：分段、停止與卡片位置'
SR.instance_variable_set(:@chat, c = chat); c.reset
UI::HtmlDialog.all.last.js.clear if UI::HtmlDialog.respond_to?(:all) && UI::HtmlDialog.all.any?
s = go.("# 檔名：掃.rb\n#{ST}")
$tm = []
def UI.start_timer(_, r = false, &b) = ($tm << b unless r; 1)
SR.send(:execute, s['id'])
seen = []
while (b = $tm.shift); b.call; seen << [C.progress && C.progress[:done], SR.instance_variable_get(:@running)]; end
ok('由計時器一批批做完，結束後回傳一次', s['status'] == 'ok' && c.messages.count { |x| x['role'] == 'result' } == 1 && c.messages.any? { |x| x['text'].to_s.include?('合計 9') } && !SR.instance_variable_get(:@pending) && SR.instance_variable_get(:@running).nil?, [s['status'], seen])
class << ScriptRunner::Core; alias_method :adv0, :advance; def advance(_ = 0) = adv0(0); end
s = go.("# 檔名：掃2.rb\n#{ST}")
SR.send(:execute, s['id']); 4.times { $tm.shift.call }
ok('執行中可從面板停止', C.busy? && SR.instance_variable_get(:@running) == s['id'] && (SR.send(:chat_action, 'do' => 'halt'); C.progress[:stopping]))
while (b = $tm.shift); b.call; end
ok('停止後狀態正確、可再執行', s['status'] == 'stopped' && !C.busy? && !SR.instance_variable_get(:@pending), s['status'])
class << ScriptRunner::Core; alias_method :advance, :adv0; end
def UI.start_timer(_, _r = false) = yield

c = chat; c.reset; c.instance_variable_set(:@turn, false)
w = ->(f, x) { File.write(File.join(DR, f), x) }
w.('移.rb', "# 1\nputs 1"); c.accept("說明文字\n〔腳本卡：drafts/移.rb〕"); c.push('user', '別的') rescue c.send(:push, 'user', '別的')
sc = c.view[:scroll]
w.('移.rb', "# 2\nputs 2"); c.sync_drafts
ms = c.messages
ok('改版的卡片移到最下方，原位置留說明', ms[0]['moved'].to_s.start_with?('移') && ms[0]['script'].nil? && ms[0]['text'] == '說明文字' && ms.last['script']['src'].end_with?('puts 2') && ms.last['script']['updated'], ms)
ok('自動改版不會拉走捲動位置', c.view[:scroll] == sc)
w.('移.rb', "# 3\nputs 3"); c.sync_drafts
ok('已在最下方就不動', c.messages.size == 3)
c.send(:push, 'note', 'x'); w.('移.rb', "# 4\nputs 4"); c.sync_drafts
ok('再次移動只留一行說明，卡片只有一張', c.messages.count { |x| x['moved'] } == 1 && c.messages.count { |x| x['script'] } == 1 && c.messages.last['script'], c.messages)
id = c.messages.last['script']['id']; r = C.run(id); c.script_done(id, r[:status], r[:text], '', r[:log]); c.finish(nil)
sc = c.view[:scroll]; c.rerun(id)
ok('再跑一次也移到最下方並捲過去', c.messages.last['script'] && c.view[:scroll] != sc)
c.send(:push, 'note', 'y'); c.accept('〔腳本卡：drafts/移.rb〕')
ok('出新卡時不留下多餘的舊卡', c.messages.count { |x| x['script'] } == 1, c.messages.map { |x| x['script'] && x['script']['status'] })
400.times { |i| c.send(:push, 'note', i.to_s) }
v = c.view; c.finish(nil); c.send_text('新的', '狀態')
ok('滿 300 則後送出訊息仍會通知捲到底', c.messages.size == 300 && c.view[:scroll] != v[:scroll])

puts '== v3.7.1 刪虛線分段、選單可停止'
C.waiting.each { |x| C.withdraw(x[:id]) }
# 提交過之後整層被列出幾次（真模型上這就是跑 36 分鐘的原因）
class Sketchup::Entities; class << self; attr_accessor :late; end; alias_method :to_a0, :to_a; def to_a = (Sketchup::Entities.late += 1 if Sketchup::Entities.late && (o = Sketchup.active_model.ops.last) && o[1] == :commit; to_a0); end
late = ->(&b) { Sketchup::Entities.late = 0; b.call; n = Sketchup::Entities.late; Sketchup::Entities.late = nil; n }
HB = "f = MK.floor('2FL')\nMK.merge_hidden(f.definition.entities, MK.scale(f.transformation), :per => 2) { |r| puts MK.hidden_text(r) }"
f = hid.(); e = f.definition.entities
ok('一次做完：提交後不再列出整層', late.() { script(HI) }.zero? && K.faces(e).size == 6)
f = hid.(); e = f.definition.entities; a0 = K.area(K.faces(e)); r = nil; pr = []
n = late.() { r = paced.(HB) { pr << C.progress } }
ok('給區塊就分段，結果相同，提交後不再列出整層', r[:status] == 'ok' && n.zero? && K.faces(e).size == 6 && (K.area(K.faces(e)) - a0).abs < 1e-6 && r[:text].include?('一般合併 6') && pr.size > 3 && pr[0][:name] == '刪虛線 一般', [r, n, pr])
b4, af = r[:text].match(/面積 ([\d.]+) → ([\d.]+)/).captures
ok('印出的前後面積等於實際面積', b4 == af && (af.to_f - a0 * (0.1 * 0.0254)**2).abs < 1e-3, [b4, af, a0])
f = hid.(); e = f.definition.entities
r = paced.(HB) { |k| C.halt if k == 2 }
ok('中途停止：做過的保留，不印結果', r[:status] == 'stopped' && K.faces(e).size == 10 && !r[:text].include?('結果：') && !C.busy?, [r, K.faces(e).size])
f = hid.(); r = paced.("# 模式：試算\n#{HB}")
ok('分段寫法的試算只分類', r[:status] == 'ok' && r[:text].include?('試算只分類') && K.faces(f.definition.entities).size == 12 && C.trials.key?(r[:id]), r)
f = hid.(); g = Build.floor('3FL'); e = g.definition.entities; Build.box(e, [0, 0, 0], [2000, 1000, 500], 0.1)
e.to_a.grep(Sketchup::Edge).each { |x| x.soft = true if x.faces[0].normal % x.faces[1].normal > 0.99 }
r = paced.("MK.floors.each { |f| MK.merge_hidden(f.definition.entities, MK.scale(f.transformation)) { |r| puts MK.name(f) + MK.hidden_text(r)[/合併 \\d+/] } }\nMK.last_step { puts '全部' }")
ok('可以一次排多層', r[:text] == "2FL合併 6\n3FL合併 6\n全部", r)
ok('有區塊時不能放在某一段裡', script("MK.each_step([1]) { MK.merge_hidden([]) { |r| } }")[:text].include?('最外層'))
# 一般規則不過的改用細長規則，仍不過的跳過並還原
[[1e9, 0, '一般不過改細長 6、細長合併 6'], [1e-9, 12, '跳過 6 條']].each do |loose, _, want|
  f = hid.(); e = f.definition.entities; Sketchup::Entities.swallow = ->(_) { true } if loose < 1
  K.singleton_class.class_eval { alias_method :me0, :merge_edge; define_method(:merge_edge) { |a, b, c, lim, k| raise '一般不過' if lim * k < 2e-6 && lim * k > 5e-7; me0(a, b, c, lim, k) }; private :merge_edge } if loose > 1
  r = paced.(HB.sub(':per => 2', ":per => 2, :loose => #{loose}"))
  K.singleton_class.class_eval { alias_method :merge_edge, :me0; private :merge_edge } if loose > 1
  ok("不過的邊：#{want}", r[:status] == 'ok' && r[:text].include?(want) && (loose > 1 || K.faces(e).size == 12), [r, K.faces(e).size])
end

pc = ->(s) { i = C.enqueue('分', s); C.withdraw(i[:id]); i[:paced] }
ok('認得有沒有分段', pc.(HB) && pc.('MK.each_step([1]) { }') && !pc.(HI) && !pc.("# MK.each_step\nputs 1") && pc.("MK.merge_hidden(e, 1) do |r|\nend"))

def UI.start_timer(_, r = false, &b) = ($tm << b unless r; 1)
class << ScriptRunner::Core; alias_method :adv0, :advance; def advance(_ = 0) = adv0(0); end
drain = -> { while (b = $tm.shift); b.call; end }
Sketchup.reset; tris; tris('2FL', 'G2'); $tm.clear
menu(:merge, defaults)
ok('選單先試算確認，再交給計時器分段做', $box.size == 1 && SR.instance_variable_get(:@pending) && $tm.size == 1, [$box, $tm.size])
2.times { $tm.shift.call }
ok('執行中看得到進度，不能再開別的指令', C.progress[:done] == 1 && C.progress[:total] == 2 && menu(:merge, defaults)[0].include?('已有腳本在執行'), C.progress)
$box.clear; SR.send(:chat_action, 'do' => 'halt'); drain.()
ok('選單指令可以停止，完成的群組保留', $box.size == 1 && $box[0].include?('完成 1／2 段') && $box[0].include?('前面完成的 1 步保留') && !C.busy? && !SR.instance_variable_get(:@pending), $box)
menu(:merge, defaults); drain.()
ok('再執行一次接著做剩下的', $box.last.include?('完成 1／1 個群組'), $box)
Sketchup.reset; fl = Build.floor('B2F'); 23.times { |i| Build.pipe(fl.definition.entities, [0, i * 1000, 0], [1, 0, 0], 114, 3000, 0.1, '0,255,0') }
n = nil; menu(:pipes, defaults); 2.times { $tm.shift.call }
SR.send(:chat_action, 'do' => 'halt'); drain.()
np = -> { fl.definition.entities.to_a.count { |x| K.inst?(x) } }
ok('圓管整理可以停止，停在整批', np.call == 10 && $box.last.include?('完成 1／3 段'), [np.call, $box])
menu(:pipes, defaults); drain.()
ok('再執行一次做完剩下的 13 支', np.call == 23 && K.faces(fl.definition.entities).empty? && $box.last.include?('直管重畫 13 支') && $box.last.include?('完成 13／13 件'), [np.call, $box])
Sketchup.reset; fl = Build.floor('B2F'); 5.times { |i| Build.pipe(fl.definition.entities, [0, i * 1000, 0], [1, 0, 0], 100 + i, 3000, 0.1, '0,255,0') }
K::Pipes.class_eval { alias_method :loose0, :loose; def loose(j) = (r = loose0(j); raise '測試壞件' if (j[:fit][:r] * 2 * @k).round == 102; r) }
menu(:pipes, defaults); drain.()
K::Pipes.class_eval { alias_method :loose, :loose0 }
ok('一件不符只取消那一件，其他照做', np.call == 4 && K.faces(fl.definition.entities).size == 92 && $box.last.include?('直管重畫 4 支') && $box.last.include?('取消 1 件（維持原狀）：測試壞件') && $box.last.include?('完成 4／5 件'), [np.call, $box])
class << ScriptRunner::Core; alias_method :advance, :adv0; end
def UI.start_timer(_, _r = false) = yield

puts '== v3.7.2 試算取消後不變慢'
# 模擬 ModraUp：第一次列出在操作裡、操作又取消，這組物件之後就很慢
$known = {}; $slow = {}; $inop = nil
module SlowIds
  def each(&b) = (raise '列出很慢' if $slow[self]; $inop ? ($inop << self unless $known[self]) : $known[self] = true; super)
  def to_a = (each { }; super)
end
module SlowOp
  def start_operation(*) = ($inop = []; super)
  def commit_operation = ($inop.each { |e| $known[e] = true }; $inop = nil; super)
  def abort_operation = ($inop.each { |e| $slow[e] = true }; $inop = nil; super)
end
# 只在這一節打開
Sketchup::Entities.prepend(SlowIds); Sketchup::Model.prepend(SlowOp)
cold = -> { $inop = nil; $slow.clear; x = hid.(); $known.clear; $slow.clear; x }
f = cold.(); m = Sketchup.active_model; e = f.definition.entities
m.start_operation('x'); e.to_a; m.abort_operation
ok('模擬得出變慢', begin; e.to_a; false; rescue RuntimeError; true; end)
cold.(); i = C.enqueue('慢', "# 模式：試算\n#{HB}"); r = C.run(i[:id]); j, v = C.approve(i[:id]); r2 = C.run(j[:id], v, true)
ok('刪虛線試算後正式執行不會慢', r[:status] == 'ok' && r2[:status] == 'ok' && $slow.empty?, [r, r2])
f = cold.(); r = script("e = MK.floor('2FL').definition.entities\nMK.dry { e.to_a }\nputs e.to_a.size")
ok('MK.dry 取消後不會慢', $slow.empty?, r)
cold.(); r = script("e = MK.floor('2FL').definition.entities\nMK.try_op('x') { e.to_a; raise 'a' }\nputs e.to_a.size")
ok('MK.op 取消後不會慢', $slow.empty?, r)
K.begin_run(o = StringIO.new); K.warm(-1); ok('準備超過時間會放棄，不卡住', K.instance_variable_get(:@warm) && !$inop)
$known.clear; $slow.clear
module SlowIds; def each(&b) = super; def to_a = super; end
module SlowOp; def start_operation(*) = super; def commit_operation = super; def abort_operation = super; end

puts '== v3.7.3 分離結構（面板「分離」鈕）'
# 樓板 5×4 m 厚 0.2，牆 5 m 長、0.2 厚、3 m 高站在樓板一邊，梁 5 m 長、0.2 寬、0.6 深掛在另一邊下方
struct_scene = lambda do |ents|
  Build.box(ents, [0, 0, 0], [5000, 4000, 200], 0.1, '128,128,128')
  Build.box(ents, [0, 0, 200], [5000, 200, 3000], 0.1, '128,128,128')
  Build.box(ents, [0, 3800, -600], [5000, 200, 600], 0.1, '128,128,128')
end
Sketchup.reset
fl = Build.floor('B1F')
g = Build.sub(fl, 'B1F_未分類_01')
struct_scene.(g.definition.entities)
p0 = K.struct_plan(g)
ok('群組：分成樓板、牆、梁三類，樓板最多', p0[:kinds].sort == %w[梁 樓板 牆].sort && p0[:keep] == '樓板' && !p0[:loose], p0[:by])
ok('試算說明列出要拆成 3 個群組', K.struct_text(p0).include?('會拆成 3 個群組'), K.struct_text(p0))
a0 = K.area(K.faces(g.definition.entities))
r = script("r = MK.struct_split(MK.find_pid(#{g.persistent_id}))\nputs MK.struct_text(r)")
gs = fl.definition.entities.to_a.select { |e| K.inst?(e) }
names = gs.map { |e| K.name(e) }.sort
ok('群組：拆成 B1F_樓板_01、牆_01、梁_01', r[:status] == 'ok' && names == %w[B1F_梁_01 B1F_樓板_01 B1F_牆_01].sort, [names, r[:text]])
ok('群組：各放到對應圖層', gs.all? { |e| K.layer(e) == K.name(e).sub(/_\d+\z/, '') }, gs.map { |e| K.layer(e) })
ok('群組：拆完總面積不變', (gs.sum { |e| K.area(K.faces(e.definition.entities)) } - a0).abs < 1e-6)
ok('群組：結果列出新群組與原群組改名', r[:text].include?('→ B1F_牆_01') && r[:text].include?('B1F_未分類_01 → B1F_樓板_01'), r[:text])
r = script("MK.struct_split(MK.find_pid(#{gs.find { |e| K.name(e) == 'B1F_牆_01' }.persistent_id}))")
ok('只有一類時只改名歸類', r[:status] == 'ok' && fl.definition.entities.to_a.any? { |e| K.inst?(e) && K.name(e) == 'B1F_牆_02' }, r[:text])

Sketchup.reset
fl = Build.floor('B1F')
struct_scene.(fl.definition.entities)
f0 = K.faces(fl.definition.entities).first
a0 = K.area(K.faces(fl.definition.entities))
p1 = K.struct_plan(f0)
ok('散面：整塊相連的面一起算', p1[:loose] && p1[:n] == 36 && p1[:kinds].size == 3, p1.slice(:n, :by))
r = script("MK.struct_split(MK.find_pid(#{f0.persistent_id}), {}, [1, 2])")
ok('數量和試算不同就停止', r[:status] == 'stopped' && K.faces(fl.definition.entities).size == 36, r[:text])
r = script("MK.struct_split(MK.find_pid(#{f0.persistent_id}), {}, #{p1[:key].inspect})")
gs = fl.definition.entities.to_a.select { |e| K.inst?(e) }
ok('散面：先包成群組再拆，散面不留', r[:status] == 'ok' && K.faces(fl.definition.entities).empty? && gs.size == 3, [r[:text], gs.map { |e| K.name(e) }])
ok('散面：拆完總面積不變', (gs.sum { |e| K.area(K.faces(e.definition.entities)) } - a0).abs < 1e-6)

Sketchup.reset
fl = Build.floor('B1F')
d = Sketchup::Definition.new('共用')
a = Build.sub(fl, 'a', d); Build.sub(fl, 'b', d)
struct_scene.(d.entities)
r = script("MK.struct_plan(MK.find_pid(#{a.persistent_id}))")
ok('共用的定義不能拆', r[:status] == 'stopped' && r[:text].include?('共用'), r[:text])
sub2 = Build.sub(Build.sub(fl, '外'), '內')
r = script("MK.struct_plan(MK.find_pid(#{sub2.persistent_id}))")
ok('更深的子群組不能拆', r[:status] == 'stopped' && r[:text].include?('第一層'), r[:text])
r = script("MK.op('a') { MK.struct_split(nil) }")
ok('不能包在 MK.op 裡', r[:text].include?('自己是一步操作'), r[:text])
ok('MK.struct_split 標為會修改模型、struct_plan 不標', 'MK.struct_split(x)' =~ C::MODIFY && 'MK.struct_plan(x)' !~ C::MODIFY)

Sketchup.reset
fl = Build.floor('B1F')
g = Build.sub(fl, 'B1F_未分類_07')
struct_scene.(g.definition.entities)
job = ScriptRunner::Tools.new(:split)
job.target = g.persistent_id
r = C.tool('分離結構_試算') { job.trial }
ok('「分離」鈕：試算不改模型、可以正式執行', r[:status] == 'ok' && job.work? && fl.definition.entities.to_a.count { |e| K.inst?(e) } == 1, r[:text])
r = C.tool('分離結構') { job.apply }
ok('「分離」鈕：正式執行拆成 3 個群組', r[:status] == 'ok' && fl.definition.entities.to_a.count { |e| K.inst?(e) } == 3, r[:text])
Sketchup.reset
Sketchup.active_model.path = '/x/demo_v1_04.osk3d'
fl = Build.floor('B1F')
g = Build.sub(fl, 'B1F_未分類_09')
struct_scene.(g.definition.entities)
mo = Sketchup.active_model
mo.selection = []; mo.active_path = nil; $box.clear
SR.split_tool
ok('「分離」沒選東西時提示先選', $box.last.to_s.include?('請先選一個群組'), $box)
mo.selection = [K.faces(g.definition.entities).first]; mo.active_path = [fl, g]; $box.clear; $yes = 7
SR.split_tool
ok('在子群組裡選面：用那個群組試算，離開群組，按「否」不改', mo.active_path.nil? && $box.any? { |t| t.include?('B1F_未分類_09') && t.include?('要照這個結果修改模型嗎') } && fl.definition.entities.to_a.count { |e| K.inst?(e) } == 1, $box)
mo.selection = [g]; $box.clear; $yes = 6
SR.split_tool
ok('選群組按「是」：拆成 3 個群組', fl.definition.entities.to_a.count { |e| K.inst?(e) } == 3, $box)
ok('「分離」不在選單清單裡', !ScriptRunner::Tools::LIST.key?(:split) && ScriptRunner::Tools::BUTTONS[:split] == '分離結構')
html = File.read(File.join(__dir__, '..', 'modraup_script_runner', 'panel.html'), :encoding => 'UTF-8')
ok('面板上方有「分離」鈕，按下呼叫 split', html.include?('id="sbtn"') && html.include?("call('split')") && html.include?("$('sbtn').disabled=$('ubtn').disabled=S.busy"))

puts '== v3.7.4 紀錄清單的說明'
i = C.enqueue('說明', "# 檔名：說明.rb\n# 模式：試算\n#\n# 量各樓層的梁\n# 第二句\nputs 1")
ok('說明略過檔名與模式，取第一句', i[:desc] == '量各樓層的梁' && C.waiting.find { |x| x[:id] == i[:id] }[:time] =~ /\A\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\z/, i)
r = C.run(i[:id]); js = JSON.parse(File.read(r[:log].sub(/log\z/, 'json')))
ok('紀錄帶說明，log 檔格式不變', C.history[0][:desc] == '量各樓層的梁' && C.history[0][:note].include?('檔名：說明.rb') && !js.key?('desc'), [C.history[0], js])
script('puts 1'); ok('沒寫說明時是空字串', C.history[0][:desc] == '')
C.tool('圓管整理_試算') { }; ok('選單指令用選單的說明', C.history[0][:desc].include?('直管重畫成圓柱'), C.history[0])
C.tool('分離結構') { }; ok('分離鈕也有說明', C.history[0][:desc].include?('拆成獨立群組'), C.history[0])

puts '== v3.7.5 復原'
Sketchup.reset
UN = ScriptRunner::Undo
mo = Sketchup.active_model
ROWS = -> { C.rows.first(3).map { |x| x[:undo] } }
say = lambda { |r| $said = nil; UN.run(r, ->(n, a) { $tell = [n, a] }) { |*x| $said = x } }
mo.start_operation('手動'); mo.commit_operation
base = mo.undos.size
script("MK.op('甲') { }")
one = C.history[0]
script('3.times { |i| MK.op("乙#{i}") { } }')
two = C.history[0]
ok('只有最後一次執行可整次復原', two[:step][1] == 3 && C.rows[0][:undo] && !C.rows[1][:undo], C.rows.first(2))
ok('舊的一次不能直接退', (C.undoable(one[:step][0]) rescue $!.message).to_s.include?('又被改過'))
say.(C.undoable(two[:step][0]))
ok('退 3 步就停，不碰前一次執行', $said[0] == 'ok' && $tell == [3, 3] && mo.undos.size == base + 1 && UN.last?(one), [$said, mo.undos.size])
C.undo_done(two, *$said, 0.1)
ok('復原留紀錄，標示已復原', two[:undone] && C.history[0][:script].start_with?('復原_') && C.history[0][:status] == 'ok' && C.rows.find { |x| x[:step] == one[:step] }[:undo], C.history[0])
mo.start_operation('手動改'); mo.commit_operation
n = mo.undos.size
say.(one); ok('後面有手動修改：補回去並說明，不多退', $said[0] == 'stopped' && $said[1].include?('又改過') && mo.undos.size == n, [$said, mo.undos.size, n])
mo.undo; say.(one); ok('退掉手動修改後可以整次復原，不碰更早的', $said[0] == 'ok' && mo.undos.size == base, $said)
script('3.times { |i| MK.op("丙#{i}") { } }'); mo.undos.shift(mo.undos.size - 2)
say.(C.history[0]); ok('復原紀錄不夠時說明只退回幾步', $said[0] == 'stopped' && $said[1].include?('只退回 2 步（共 3 步）'), $said)
script("# 模式：試算\nMK.op('丁') { }"); ok('試算沒有可復原的步數', C.history[0][:step].nil?)
script("MK.op('失敗') { raise '不符' }"); ok('取消的操作不留標記', C.history[0][:step].nil?)
script("MK.op('戊') { }"); it = C.history[0]; mk = UN.mark
Sketchup.reset; ok('換模型後不能退', !C.rows.first[:undo] && mk.end_with?(':1'))
Sketchup.active_model = mo; keep = SR.instance_variable_get(:@chat); SR.instance_variable_set(:@chat, panel)
SR.undo_run(it[:step][0]); ok('面板：整次復原並解除執行中', it[:undone] && !SR.instance_variable_get(:@pending) && UN.mark != mk && panel.messages.last['text'].include?('已退回 1 步'), [it, panel.messages.last])
ok('Claude 看得到已復原', SR.send(:context).include?('使用者已復原'), SR.send(:context))
n = mo.undos.size; script("MK.op('己') { }"); SR.undo_one; ok('上方「復原」退一步', mo.undos.size == n)
SR.undo_run('沒有'); ok('找不到紀錄時說明', SR.instance_variable_get(:@message).include?('找不到'))
Sketchup.define_singleton_method(:send_action) { |_| false }
SR.undo_one; ok('不支援時說明用 Cmd+Z', SR.instance_variable_get(:@message).include?('Cmd+Z'))
SR.instance_variable_set(:@message, ''); SR.instance_variable_set(:@chat, keep)

puts '== v3.7 停止與繼續'
def c.signal(_) = nil
$sent.clear
ok('送出後在回覆中', c.running?)
c.send_text('第二則', '狀態'); c.send_text('第三則', '狀態')
c.stop; c.finish(nil)
ok('停止後保留排隊訊息，不自動送出', !c.running? && c.view[:halted] && c.view[:queued] == 2 && $sent.empty?, c.view.slice(:halted, :queued))
c.resume
ok('繼續時先送排隊的第一則', c.running? && !c.view[:halted] && c.view[:queued] == 1 && $sent.last.to_s.include?('第二則'), $sent)
c.stop; c.finish(nil); c.send_text('第四則', '狀態')
ok('停止後直接送新訊息，順序不變', $sent.last.to_s.include?('第三則') && c.view[:queued] == 1)
c.event('type' => 'result', 'subtype' => 'success'); ok('接著送出第四則', $sent.last.to_s.include?('第四則') && c.view[:queued].zero?)
c.stop; c.finish(nil); $sent.clear; c.resume
ok('沒有排隊時請 Claude 接著做', $sent.last.to_s.include?('請繼續') && c.messages.last['text'] == '繼續')
c.finish(nil); n = $sent.size; c.resume
ok('沒有停止過就沒有繼續', $sent.size == n && !c.view[:halted])
c.start('x'); c.send_text('留著', ''); c.stop; c.finish(nil); c.reset
ok('開新對話會清掉排隊', c.view[:queued].zero? && !c.view[:halted])
SR.instance_variable_set(:@chat, panel)

puts '== v3.8.0：指示、時間、釘選、旁聊、備份'
c = chat
c.send(:push, 'user', '要留著'); first = c.messages.last['mid']; c.pin(first)
400.times { |i| c.send(:push, 'note', i.to_s) }
ok('釘選的不會被移掉、總數仍 300', c.messages.size == 300 && c.find_message(first)&.fetch('pin'))
ok('每則有編號與時間', c.messages.all? { |m| m['mid'] && m['time'] } && c.messages.map { |m| m['mid'] }.uniq.size == 300)
c.pin(first); ok('再按一次取消釘選', !c.find_message(first)['pin'])
c.send(:restore, 'messages' => [{ 'role' => 'user', 'text' => '舊' }, { 'role' => 'note', 'text' => 'b', 'mid' => 7 }])
ok('舊對話補編號、不補時間', c.messages[0]['mid'] == 8 && c.messages[0]['time'].nil?)
md = File.join(ScriptRunner::BASE, 'MD'); FileUtils.mkdir_p(md)
Sketchup.active_model.path = '/x/demo_v1_1.osk3d'
ok('沒有指示檔時為空', SR.send(:guide_files).empty?)
gf = File.join(md, '修圖指示_demo.md'.unicode_normalize(:nfd)); File.write(gf, '鐵則甲')
File.write(File.join(md, '修圖指示_電氣.md'), '電氣規則')
File.write(File.join(md, '修圖指示_通用.md'), '共同乙')
nm = -> { SR.send(:guide_files).map { |f| File.basename(f, '.md').unicode_normalize.sub('修圖指示_', '') } }
ok('通用在前、專用在後', nm.call == %w[通用 demo], nm.call)
c.guide = -> { SR.send(:guide_files) }
c.send(:command); sp = File.read(File.join(CH, 'system_prompt.md'), :encoding => 'UTF-8')
ok('指示放進系統提示', sp.include?('# 修圖指示') && sp.include?('鐵則甲') && sp.include?('共同乙') && !sp.include?('電氣規則'))
ok('狀態列寫出指示版本', begin; o = SR.instance_variable_get(:@chat); o.guide = c.guide; SR.send(:context).include?('修圖指示：'); end)
Sketchup.active_model.path = '/x/other.osk3d'
c.send(:command); sp = File.read(File.join(CH, 'system_prompt.md'), :encoding => 'UTF-8')
ok('別的模型只用通用', sp.include?('共同乙') && !sp.include?('鐵則甲') && nm.call == %w[通用])
Sketchup.active_model.path = '/x/電氣_v1_01.osk3d'.unicode_normalize(:nfd); ok('電氣模型用通用＋電氣', nm.call == %w[通用 電氣], nm.call)
r1 = C.enqueue('險', "e.explode\ng.transform_entities(t, x)"); ok('改壞過的寫法與沒有試算會提醒', r1[:risky].size == 3, r1[:risky])
r2 = C.enqueue('穩', "# 模式：試算\nMK.op('a') { }"); ok('有試算、沒有危險寫法就不提醒', r2[:risky].empty? && r2[:trial], r2[:risky])
ok('註解裡提到不算', C.enqueue('註', "# 不用 explode\nputs 1")[:risky].empty?)
[r1, r2].each { |x| C.withdraw(x[:id]) }
bd = Dir.mktmpdir; mo = Sketchup.active_model; mo.path = File.join(bd, 'demo_v1_1.osk3d'); File.write(mo.path, '原')
bk = -> { begin; SR.send(:backup_model); 'ok'; rescue StandardError => e; e.message; end }
ok('不支援另存副本時講清楚', bk.call.include?('不能另存副本'))
def mo.save_copy(f) = File.write(f, '含未存檔')
ok('備份產生副本、原檔不動', bk.call == 'ok' && Dir[File.join(bd, '備份', 'demo_v1_1_備份_*.osk3d')].size == 1 && File.read(mo.path) == '原')
def mo.save_copy(_) = false
sleep 1.1
ok('沒有產生檔案就報錯', bk.call.include?('沒有產生備份檔'))
si = ScriptRunner::SideChat.new(File.join(CH, 'side'), File.expand_path('../modraup_script_runner/prompt.md', __dir__), -> { '/bin/echo' })
c.instance_variable_set(:@session, nil); si.open_from(c, c.messages[0]); ok('主對話還沒開始不能旁聊', !si.open?)
c.instance_variable_set(:@session, 'S1'); before = c.messages.size; si.open_from(c, c.messages[0])
ok('旁聊用副本、接主對話', si.open? && si.session == 'S1' && si.send(:command).include?('--fork-session') && !c.send(:command).include?('--fork-session'))
si.send(:accept, "```ruby\n# 檔名：x.rb\nputs 1\n```"); ok('旁聊不會產生腳本卡、不寫進主對話', si.messages.last['script'].nil? && c.messages.size == before && C.waiting.none? { |x| x[:name].start_with?('x') })
ok('旁聊不留檔', !File.exist?(File.join(CH, 'side', 'state.json')))
si.close; ok('關閉後不顯示', si.view.nil?)

puts '== v3.9.0：流程清單、復原上限、紀錄再跑一次'
fd = Dir.mktmpdir; ff = File.join(fd, '流程清單_01FL.md'.unicode_normalize(:nfd)); kept = nil
src = "# 標題甲\n\n> 說明\n\n## 開工前\n- [x] 柱\n- [ ] 核對\n\n## 主流程\n- [ ] 1. 查\n  - [ ] 細項\n- [ ] 同名\n- [ ] 同名\n\n## Side job\n- [ ] 舊的\n\n## 完成後\n- [ ] 收尾\n"
fl = ScriptRunner::Flow.new(fd) { |n| kept = n }
ok('沒有清單時不出錯', fl.view == { :files => [] } && fl.brief.nil?)
File.write(ff, src); v = fl.view
ok('讀出分段與進度，side job 不算進度', v[:title] == '標題甲' && v[:done] == 1 && v[:total] == 7 && v[:now][:text] == '核對' && v[:sections].map { |x| x[:side] } == [false, false, true, false], v)
ok('子項有縮排', v[:sections][1][:items][1][:depth] == 1)
ok('狀態列一行寫檔名、進度、目前', fl.brief == '流程清單：MD/流程清單_01FL.md（完成 1／7；目前：核對；side job 未完 1 項）', fl.brief)
fl.check('01FL', 6, '核對', true)
ok('勾選只改那一行', File.read(ff) == src.sub('- [ ] 核對', '- [x] 核對') && fl.view[:now][:text] == '1. 查')
File.write(ff, "新增一行\n" + File.read(ff)); fl.check('01FL', 6, '核對', false)
ok('Claude 插過行也勾到對的那一項', File.read(ff).include?('- [ ] 核對'))
was = File.read(ff); er = begin; fl.check('01FL', 0, '同名', true); nil; rescue RuntimeError => e; e.message; end
ok('找不到唯一一項就不改', er.to_s.include?('剛被改過') && File.read(ff) == was)
fl.add('01FL', "補\n量 "); b = File.read(ff)
ok('side job 加在該段最後並註明從哪裡來', b.include?("- [ ] 舊的\n- [ ] 補 量（從「核對」插入）\n\n## 完成後"), b)
ok('空白不加', begin; fl.add('01FL', ' '); false; rescue RuntimeError; File.read(ff) == b; end)
File.write(File.join(fd, '流程清單_02FL.md'), '- [ ] 甲'); File.utime(Time.now + 5, Time.now + 5, File.join(fd, '流程清單_02FL.md'))
ok('沒選過就用最近改的', fl.view[:name] == '02FL')
fl.pick('01FL'); ok('選過就記住', kept == '01FL' && fl.view[:name] == '01FL' && ScriptRunner::Flow.new(fd, kept).view[:name] == '01FL')
ok('只能選清單裡有的檔', begin; fl.pick('../x'); false; rescue RuntimeError; true; end)
fl.add('02FL', '乙'); ok('沒有 side job 段就補上', File.read(File.join(fd, '流程清單_02FL.md')) == "- [ ] 甲\n\n## Side job\n- [ ] 乙（從「甲」插入）\n", File.read(File.join(fd, '流程清單_02FL.md')))
File.binwrite(ff, "\xff\xfe- [ ] x"); ok('編碼不對時顯示原因，面板不會壞', fl.view[:error].to_s.include?('UTF-8') && fl.brief.nil?)

rs = C.enqueue('多步', "# 模式：試算\n101.times { MK.op('a') { } }"); r = C.run(rs[:id])
ok('試算印出估計步數並提醒', r[:status] == 'ok' && r[:text].include?('估計約 101 步') && C.trials[rs[:id]][:steps] == 101, r[:text])
rs2 = C.enqueue('少步', "# 模式：試算\nMK.op('a') { }"); ok('步數少不提醒', !C.run(rs2[:id])[:text].include?('估計約'))
C.history.unshift({ :script => 'x.rb', :step => ['R1', 106], :time => 't', :status => 'ok' }); Sketchup.active_model.set_attribute('ClaudePanel', 'step', 'R1:106')
ok('超過 100 步不給整次復原', !C.rows[0][:undo] && C.rows[0][:deep] && begin; C.undoable('R1'); false; rescue ScriptRunner::Kit::Stop => e; e.message.include?('106 步'); end)
C.history[0][:step] = ['R1', 100]; Sketchup.active_model.set_attribute('ClaudePanel', 'step', 'R1:100')
ok('100 步以內照常可以復原', C.rows[0][:undo] && !C.rows[0][:deep]); C.history.shift

q = C.enqueue('查一下', "# 參數：樓層=B1F\nputs MK.param('樓層')"); C.run(q[:id], '樓層' => '01FL'); h = C.history[0]
ok('唯讀紀錄可再跑，記得參數', h[:again] && h[:values]['樓層'] == '01FL' && C.again(h[:key])[1].include?('MK.param'), h)
SR.instance_variable_set(:@pending, false)
SR.send(:rerun_log, 'key' => h[:key], 'values' => { '樓層' => '02FL' }); 
UI.respond_to?(:fire) && UI.fire
ok('從紀錄再跑一次', C.history[0][:script] == h[:script] && C.history[0][:output].include?('02FL'), C.history[0]) unless C.busy? || SR.instance_variable_get(:@pending)
md0 = C.enqueue('改', "MK.op('a') { }"); C.run(md0[:id]); ok('會修改的不能從紀錄再跑', !C.history[0][:again] && begin; C.again(C.history[0][:key]); false; rescue ScriptRunner::Kit::Stop; true; end)
SR.send(:keep_layout, 'open=1;tab=side;w=320'); ok('右欄位置記得', SR.instance_variable_get(:@layout) == 'open=1;tab=side;w=320')
SR.send(:keep_layout, '<script>'); ok('不收奇怪的內容', SR.instance_variable_get(:@layout) == 'open=1;tab=side;w=320')

puts '== v3.10.0：會動到電腦的提醒、復原回饋、破圖計數'
pc = ->(s) { x = C.enqueue('電腦', s); C.skip(x[:id]); x[:pc] }
hits = ["File.delete('a')", "File.read 'a'", "system('ls')", 'system "ls"', 'puts `ls`', '%x(ls)', "Dir['*']", "require 'net/http'", "require_relative 'a'", "FileUtils.rm_rf('a')", "eval('1')", "IO.popen('ls')",
        "open('a')", "load 'a.rb'", "Kernel.exec('a')", "ENV['HOME']", "Object.const_get('File')", "UI.openURL('http://a')", 'm.save', "m.save_as('a')", 'ScriptRunner.undo_one', "Sketchup.send_action('a')", '::File.write("a", "b")']
bad = hits.reject { |s| pc.(s) }; ok('讀寫檔案、執行程式、連網都會標示', bad.empty?, bad)
fine = ["puts File.basename(m.path)", "File.extname(x)", "MK.data('梁表')", "x.map(&:to_f).inject(:+)", "m.definitions.load(x)", "x.send(:+, 1)", "puts '系統 system 說明'", "# File.delete('a')\nputs 1", "MK.op('a') { }", "require 'json'", "x.open?", 'profile = 1; puts profile']
bad = fine.select { |s| pc.(s) }; ok('一般查詢與修改不誤報', bad.empty?, bad)
x = C.enqueue('讀檔', "puts File.exist?('/x') ? File.read('/x') : 0"); C.run(x[:id]); h = C.history[0]
ok('紀錄也帶標示', h[:pc] == true && h[:again], h)
n = C.history.size; SR.instance_variable_set(:@pending, false)
SR.send(:rerun_log, 'key' => h[:key], 'values' => {}); w = C.waiting.find { |i| i[:name].start_with?('讀檔') }
ok('沒看過警告就不直接再跑，放回待執行', C.history.size == n && w && SR.instance_variable_get(:@message).include?('動到電腦'), SR.instance_variable_get(:@message)); C.skip(w[:id])
SR.send(:rerun_log, 'key' => h[:key], 'values' => {}, 'pc' => true); ok('看過警告就照常再跑', C.history[0][:script].start_with?('讀檔') && C.history[0][:status] == 'ok', C.history[0])

Sketchup.reset; mo = Sketchup.active_model
Sketchup.define_singleton_method(:send_action) { |a| { 'editUndo:' => :undo, 'editRedo:' => :redo }[a].then { |z| z ? (active_model.send(z); true) : false } }
def UI.start_timer(_, _r = false) = yield
keep = SR.instance_variable_get(:@chat); SR.instance_variable_set(:@chat, panel); SR.instance_variable_set(:@pending, false)
msg = -> { SR.instance_variable_get(:@message) }
script("MK.op('甲') { }\nMK.op('乙') { }"); it = C.history[0]
SR.undo_one; ok('退一步會說退了哪支、還剩幾步', msg.().include?('第 2 步，還剩 1 步') && C.history[0][:script].start_with?('復原_') && !it[:undone] && panel.messages.last['text'].include?('還剩 1 步'), [msg.(), C.history[0]])
rw = C.rows.find { |r| r[:step] == it[:step] }; ok('退掉一步後仍可整次復原剩下的', rw[:undo] && rw[:left] == 1, rw)
SR.undo_one; ok('退完標示已復原', msg.().include?('全部退回') && it[:undone] && !SR.instance_variable_get(:@pending), msg.())
script("MK.op('丙') { }\nMK.op('丁') { }\nMK.op('戊') { }"); it = C.history[0]; SR.undo_one; SR.undo_run(it[:step][0])
ok('先退一步再整次復原，步數正確', it[:undone] && panel.messages.last['text'].include?('已退回 2 步') && UN.mark == '', panel.messages.last)
gm = mo.entities.add_group; real = Sketchup.method(:send_action).unbind.bind(Sketchup)
Sketchup.define_singleton_method(:send_action) { |_| mo.entities.drop(gm); true } # 模擬模型的復原只退標記，這裡自己移掉
SR.undo_one; Sketchup.define_singleton_method(:send_action, real)
ok('手動修改也說明', msg.().include?('不是面板做的'), msg.())
SR.undo_one; ok('沒有可退的不說已復原', msg.().include?('看不出模型有變') && !SR.instance_variable_get(:@pending), msg.())
SR.instance_variable_set(:@message, ''); SR.instance_variable_set(:@chat, keep)

# 每組兩片面，回傳重疊對數；座標 mm
ov = lambda do |a, b, *args|
  Sketchup.reset; f = Build.floor('B1F'); [a, b].each_with_index { |q, i| Build.face(Build.sub(f, "片#{i}").definition.entities, q, 0.1) }
  K.overlap_count(f, *args)
end
sq = ->(x, y, z, w = 1000) { [[x, y, z], [x + w, y, z], [x + w, y + w, z], [x, y + w, z]] }
ok('同向重疊算一對', ov.(sq.(0, 0, 0), sq.(500, 500, 0)) == 1)
ok('反向貼合不算', ov.(sq.(0, 0, 0), sq.(500, 500, 0).reverse).zero?)
ok('邊碰邊、差 10 mm、離開都不算', [sq.(1000, 0, 0), sq.(0, 0, 10), sq.(5000, 0, 0)].all? { |q| ov.(sq.(0, 0, 0), q).zero? })
ell = [[0, 0, 0], [3000, 0, 0], [3000, 1000, 0], [1000, 1000, 0], [1000, 3000, 0], [0, 3000, 0]]
ok('只有外框重疊不算（L 形缺口）', ov.(ell, sq.(1500, 1500, 0)).zero? && ov.(ell, sq.(500, 500, 0)) == 1)
ok('直立面也算', ov.([[0, 0, 0], [1000, 0, 0], [1000, 0, 1000], [0, 0, 1000]], [[500, 0, 200], [1500, 0, 200], [1500, 0, 800], [500, 0, 800]]) == 1)
ok('可以限定範圍', ov.(sq.(0, 0, 0), sq.(500, 500, 0), [50, 50], [60, 60]).zero?)
Sketchup.reset; f = Build.floor('B1F'); [0, 1].each { |i| g = Build.sub(f, i.zero? ? '板' : '板_原圖'); Build.face(g.definition.entities, sq.(0, 0, 0), 0.1) }
ok('略過原圖群組', K.overlap_count(f).zero?)
r = script("f = MK.floor('B1F'); puts MK.overlap_count(f)"); ok('腳本可用、算唯讀', r[:text] == '0' && C.history[0][:mode] == 'read', r)

puts '== v3.11.0：個人設定與一鍵更新'
ST = ScriptRunner::Settings; UP = ScriptRunner::Update
Sketchup.reset; m = Sketchup.active_model; ST['模型檔名開頭'] = 'demo_v1'
ok('檔名開頭依設定檔檢查', script('MK.guard!')[:status] == 'ok' && (m.path = '/x/別的.osk3d'; script('MK.guard!')[:text].include?('demo_v1')))
ok('卡片也標示要用的模型', (x = C.enqueue('卡', 'MK.guard!'); C.skip(x[:id]); x[:target] == 'demo_v1'), x)
File.write(ST::FILE, '{壞'); r = script('MK.guard!'); ok('設定檔壞掉時停止，不當成沒有限制', r[:status] == 'stopped' && r[:text].include?('設定.json'), r)
File.write(ST::FILE, '{}'); ok('沒設就不限定', script('MK.guard!')[:status] == 'ok'); ST['自動檢查新版'] = false

wrk = Dir.mktmpdir; home = File.join(wrk, 'Plugins'); FileUtils.mkdir_p(home)
src = File.expand_path('..', __dir__); FileUtils.cp_r([File.join(src, 'modraup_script_runner.rb'), File.join(src, 'modraup_script_runner')], home)
now = ScriptRunner::VERSION; nv = '99.0.0'
pack = lambda do |name, extra = nil, ver = nv|
  d = Dir.mktmpdir; FileUtils.cp_r(Dir[File.join(home, '*')], d)
  f = File.join(d, 'modraup_script_runner.rb'); File.write(f, File.read(f).sub(/VERSION = '[\d.]+'/, "VERSION = '#{ver}'"))
  extra&.call(d); out = File.join(wrk, name); system('/usr/bin/zip', '-qry', out, '.', :chdir => d); out
end
good = pack.('good.rbz')
# 假的 GitHub：不連網，把檔案複製到下載位置
gh = { :rbz => good, :json => nil, :ok => true, :urls => [] }
rel = lambda do |v = nv, h = {}|
  n = "modraup_claude_panel_v#{v.tr('.', '_')}.rbz"
  { 'tag_name' => "v#{v}", 'body' => '說明', 'assets' => [{ 'name' => n, 'size' => 9, 'digest' => "sha256:#{Digest::SHA256.file(gh[:rbz]).hexdigest}", 'browser_download_url' => "https://github.com/#{UP::REPO}/releases/download/v#{v}/#{n}" }.merge(h)] }
end
fetch = lambda do |url, to|
  gh[:urls] << url; js = File.join(wrk, 'l.json'); File.write(js, gh[:json].is_a?(String) ? gh[:json] : JSON.generate(gh[:json] || rel.()))
  Process.spawn(gh[:ok] ? '/bin/cp' : '/usr/bin/false', url == UP::API ? js : gh[:rbz], to)
end
$inst = nil
Sketchup.define_singleton_method(:install_from_archive) { |f| $inst.call(f) }
unpack = ->(f) { system('/usr/bin/unzip', '-qqo', f, '-d', home) }
cnt = 0; make = -> { UP.new(File.join(wrk, "u#{cnt += 1}"), now, home, fetch) }
wait = ->(u) { 200.times { break unless u.busy?; u.poll; sleep 0.01 }; u }
found = -> { u = make.(); u.check; wait.(u) }
u = found.(); ok('找到新版並附更新內容', u.state == :found && u.view[:version] == nv && u.view[:note] == '說明', u.view)
ok('只連自己的儲存庫', gh[:urls].all? { |x| x.start_with?("https://api.github.com/repos/#{UP::REPO}/") }, gh[:urls])
gh[:json] = rel.(now); u = found.(); ok('已是最新版會說明', u.state == :latest && u.text.include?(now), u.view)
gh[:json] = rel.('3.9.9'); ok('版本用數字比較，舊版不提醒', found.().state == :latest)
{ '別的網址' => { 'browser_download_url' => 'https://evil.example/a.rbz' }, '沒有指紋' => { 'digest' => nil }, '檔案太大' => { 'size' => 9**12 } }.each { |k, h| gh[:json] = rel.(nv, h); u = found.(); ok("#{k}就不下載", u.state == :error && (u.download; !u.busy?), u.view) }
gh[:json] = rel.().merge('prerelease' => true); ok('測試版不提醒', found.().state == :latest)
['<html>', '[]', '{"tag_name":"v99.0.0","assets":[1]}'].each { |s| gh[:json] = s; ok("看不懂的回應不當機 #{s[0, 8]}", %i[error latest].include?(found.().state)) }
gh[:json] = nil; gh[:ok] = false; ok('沒有網路時說明', found.().text.include?('連不上')); u = make.(); u.check(true); wait.(u); ok('自動檢查失敗不打擾', u.state == :idle && u.text.empty?, u.view)
gh[:ok] = true
get = ->(f) { gh[:rbz] = f; u = found.(); u.download; wait.(u) }
u = get.(good); ok('下載後核對通過', u.state == :ready, u.view)
u = found.(); gh[:rbz] = pack.('other.rbz', ->(d) { File.write(File.join(d, 'modraup_script_runner/x.rb'), '1') }); u.download; wait.(u)
ok('指紋不符就刪除、不安裝', u.state == :found && u.text.include?('不一致') && Dir[File.join(wrk, "u#{cnt}", '*.rbz')].empty?, u.view)
{ '夾帶別的外掛' => [->(d) { File.write(File.join(d, 'evil.rb'), '1') }, '不該有'], '捷徑' => [->(d) { File.symlink('/etc/hosts', File.join(d, 'modraup_script_runner/a.rb')) }, '捷徑'],
  '語法錯誤' => [->(d) { File.write(File.join(d, 'modraup_script_runner/hub.rb'), 'def (') }, 'hub.rb'], '缺檔' => [->(d) { FileUtils.rm(File.join(d, 'modraup_script_runner/main.rb')) }, '不完整'] }.each do |k, (f, t)|
  u = get.(pack.("#{k}.rbz", f)); ok("安裝檔有問題就不裝：#{k}", u.state == :found && u.text.include?(t), u.view)
end
u = get.(pack.('ver.rbz', nil, '98.0.0')); ok('安裝檔版本要和標示相同', u.text.include?('98.0.0'), u.view)

$inst = ->(_) { raise Interrupt }; u = get.(good); e = (u.install; nil) rescue $!
ok('使用者取消安裝，版本不變', e.is_a?(K::Stop) && e.message.include?('取消') && u.on_disk == now && u.state == :ready, e)
$inst = ->(_) { raise 'x' }; shown = []; u = get.(good); u.define_singleton_method(:reveal) { shown << 1 }; u.install
ok('自動裝不了就改成手動安裝', u.state == :manual && u.text.include?('擴充功能管理員') && shown == [1] && u.on_disk == now, u.view)
unpack.(good); ok('手動裝好後會發現', u.view[:state] == :done && u.text.include?('重開'), u.view)
FileUtils.rm_rf(Dir[File.join(home, '*')]); FileUtils.cp_r([File.join(src, 'modraup_script_runner.rb'), File.join(src, 'modraup_script_runner')], home)
$inst = unpack; u = get.(good); u.install; dir = File.join(wrk, "u#{cnt}")
ok('一鍵安裝完成，提醒重開', u.state == :done && u.on_disk == nv && Dir[File.join(dir, "backup_v#{now}_*.rbz")].size == 1, u.view)
ok('重開前介面仍用舊檔', ScriptRunner::Asset.read(File.join(ScriptRunner::ROOT, 'panel.html')).include?('update_get'))
u2 = UP.new(dir, nv, home, fetch); ok('更新後可以退回上一版', u2.view[:back] == now, u2.view)
u2.restore; ok('退回後回到舊版，且不再提醒那一版', u2.on_disk == now && u2.state == :done && ST['略過的版本'] == nv, u2.view)
gh[:rbz] = good; u = UP.new(dir, now, home, fetch); u.check(true); wait.(u); ok('略過的版本自動檢查不提醒', u.state == :idle); u.check; wait.(u); ok('手動檢查仍看得到', u.state == :found, u.view)
u.skip; File.delete(File.join(dir, 'last.txt')); ST['自動檢查新版'] = false; u.auto; ok('關掉自動檢查就不連網', !u.busy?)
ST['自動檢查新版'] = true; u.auto; ok('開啟時一天查一次', u.busy?); wait.(u); u.auto; ok('當天不重複查', !u.busy?); ST['自動檢查新版'] = false

keep = SR.instance_variable_get(:@update); u = make.(); SR.instance_variable_set(:@update, u); u.check; wait.(u)
SR.send(:chat_action, 'do' => 'update_get'); 200.times { break if u.state == :done; SR.send(:update_step); sleep 0.01 }
ok('按一次「更新」就下載並裝好', u.state == :done, u.view); SR.instance_variable_set(:@update, keep)

puts '== v3.11.1：資料集中在 ruby/'
h = Dir.mktmpdir; top = File.join(h, 'Documents/modraup'); FileUtils.mkdir_p(File.join(top, 'ruby/tools'))
ok('ruby/ 裡沒有資料時用原位置', ScriptRunner.data_dir(h) == top)
FileUtils.mkdir_p([File.join(top, 'ruby/drafts'), File.join(top, 'drafts')]); ok('資料在 ruby/ 就用 ruby/，外層有空資料夾也一樣', ScriptRunner.data_dir(h) == File.join(top, 'ruby'))
c = ScriptRunner::Chat.new(Dir.mktmpdir, File.join(ScriptRunner::ROOT, 'prompt.md'), -> { '/bin/echo' }); c.instance_variable_set(:@claude, '/bin/echo')
c.send(:command); ok('工作資料夾就是資料夾時不多說', !c.instance_variable_get(:@sys).include?('# 檔案位置'))
c.configure('folder', h); cmd = c.send(:command); sys = c.instance_variable_get(:@sys)
ok('工作資料夾不同時告訴 Claude 完整位置', sys.include?(File.join(ScriptRunner::DRAFTS, 'xxx.rb')) && cmd.each_cons(2).include?(['--add-dir', ScriptRunner::BASE]), sys[-400..])

puts '== v3.12.0：不同案的模型用不同對話'
CH = ScriptRunner::Chat
{ '/x/大樓_v1_2.skp' => '大樓', '大樓_v2_3.skp' => '大樓', '大樓_v1_2_備份_20270102_093253.skp' => '大樓', '廠房電氣_v1.skp' => '廠房電氣', 'Tower V2 final.skp' => 'Tower', '倉庫.skp' => '倉庫', '倉庫_備份_20270102_093253.skp' => '倉庫', 'v1_2.skp' => 'v1_2', '' => '', '（尚未存檔的新模型）' => '' }.each { |f, k| ok("案名 #{f}", CH.case_name(f) == k, CH.case_name(f)) }
cdir = Dir.mktmpdir; kase = '大樓'; got = []
mk = lambda { x = CH.new(cdir, File.join(ScriptRunner::ROOT, 'prompt.md'), -> { '/bin/echo' }); x.model_case = -> { kase }; x.define_singleton_method(:spawn) { |_| @pid = nil }; x.define_singleton_method(:write) { |d| got << d }; x }
fin = lambda { |x, t = nil| x.send(:accept, t) if t; x.instance_variable_set(:@reply, { 'result' => 'x' }); x.send(:finish, nil) }
src = ->(n) { "好\n```ruby\n# 檔名：#{n}.rb\nputs 1\n```" }
c = mk.(); ok('空對話不提示', c.view[:case][:tip].nil?)
c.send_text('整理大樓', ''); fin.(c, src.('甲')); sid = c.messages.last['script']['id']
ok('第一則訊息記下是哪一案，同一案不提示', c.view[:case].slice(:own, :tip) == { :own => '大樓', :tip => nil } && c.case_of(sid) == '大樓', c.view[:case])
ok('重開後仍記得', mk.().view[:case][:own] == '大樓')
kase = ''; ok('沒有開模型或還沒存檔時不提示', c.view[:case][:tip].nil?)
kase = '廠房'; v = c.view[:case]; ok('開別案就提示，不自動切換', v[:tip] == 'other' && v[:old].nil? && c.messages.any?, v)
c.stay; ok('留在這裡後不再提示，案名不變', c.view[:case][:tip].nil? && c.view[:case][:own] == '大樓')
c.send_text('看一下廠房', ''); c.send_text('排隊', ''); kase = '大樓'; fin.(c, src.('乙'))
ok('留在這裡時寫的卡片記為當時的模型', c.messages.reverse.find { |m| m['script'] }['script']['case'] == '廠房')
fin.(c, src.('丙')); ok('排隊的訊息用送出時的模型', c.messages.reverse.find { |m| m['script'] }['script']['case'] == '廠房')
kase = '廠房'; c.reset; ok('開新對話：舊卡片仍記得是哪一案', c.view[:case][:tip].nil? && c.case_of(sid) == '大樓' && c.view[:history][0][:case] == '大樓', c.view[:history])
c.send_text('整理廠房', ''); fin.(c); kase = '大樓'; v = c.view[:case]; ok('回到原本那案會找到舊對話', v[:tip] == 'other' && v[:old][:title] == '整理大樓', v)
c.open_history(v[:old][:id]); ok('切換後接回那一案', c.view[:case][:own] == '大樓' && c.view[:case][:tip].nil? && c.view[:history].map { |h| h[:case] } == ['廠房'], c.view[:case])
st = JSON.parse(File.read(File.join(cdir, 'state.json'))); st.delete('case'); st['messages'].each { |m| m['script']&.delete('case') }; File.write(File.join(cdir, 'state.json'), JSON.generate(st))
c = mk.(); ok('以前的對話沒有記錄：先問，不自己認定', c.view[:case][:tip] == 'unknown' && c.case_of(sid) == '', c.view[:case])
c.send_text('繼續', ''); fin.(c); ok('沒回答前送訊息也不認定', c.view[:case][:tip] == 'unknown')
now = Time.now; real = Time.method(:now); Time.define_singleton_method(:now) { now }; c.send(:archive); c.send(:archive); Time.define_singleton_method(:now, real)
ok('同一毫秒封存兩次不互相蓋掉', c.history.size == 3, c.history.size); Dir[File.join(cdir, 'history', '*.json')].sort.last(2).each { |f| File.delete(f) }; c.instance_variable_set(:@history, nil)
c.bind_case; ok('回答後記下，舊卡片一起算這一案', c.view[:case][:own] == '大樓' && c.case_of(sid) == '大樓')
kase = '廠房'; c.bind_case; ok('已經有案名就不能改記', c.view[:case][:own] == '大樓')

Sketchup.reset; mo = Sketchup.active_model; mo.path = '/x/廠房_v1_0.skp'; was = SR.instance_variable_get(:@chat); SR.instance_variable_set(:@chat, c); c.model_case = -> { CH.case_name(C.model_path) }
c.messages.clear; c.instance_variable_set(:@at, '大樓'); c.send(:accept, src.('丁')); sid = c.messages.last['script']['id']; SR.instance_variable_set(:@message, '')
runs = -> { C.history.count { |h| h[:sid] == sid } }
SR.send(:run_card, 'id' => sid); ok('別案的卡片沒看過警告就不執行', runs.().zero? && C.find(sid) && SR.instance_variable_get(:@message).include?('「大樓」'), SR.instance_variable_get(:@message))
ok('告訴 Claude 現在是別案', SR.send(:context).include?('這段對話原本是「大樓」，現在開的是「廠房」'), SR.send(:context))
SR.send(:run_card, 'id' => sid, 'other' => true); drain.() if defined?(drain)
ok('看過警告就能執行', runs.() == 1, C.history[0])
c.instance_variable_set(:@turn, false); SR.send(:rerun, 'id' => sid); ok('再跑一次也要先看過警告', C.history.count { |h| h[:script].include?('丁') } == 1)
mo.path = '/x/大樓_v1_9.skp'; nid = c.messages.reverse.find { |m| m['script'] }['script']['id']; SR.send(:run_card, 'id' => nid); ok('同一案的新版本直接執行', C.history.count { |h| h[:script].include?('丁') } == 2, C.history[0])
ok('同一案時不多說', !SR.send(:context).include?('這段對話原本'))
n = c.messages.size; c.instance_variable_set(:@turn, true); SR.send(:chat_action, 'do' => 'case_new'); ok('回覆中不能換對話', c.messages.size == n); c.instance_variable_set(:@turn, false)
SR.send(:chat_action, 'do' => 'case_new'); ok('提示的「開新對話」', c.messages.empty?); SR.instance_variable_set(:@chat, was)

puts "\n共 #{$n} 項，失敗 #{$bad} 項"
exit($bad.zero?)
