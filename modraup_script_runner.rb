# ModraUp Claude 面板：註冊檔。只負責登記名稱、版本與說明，功能在 modraup_script_runner/ 資料夾。
module ScriptRunner
  VERSION = '3.10.0' unless const_defined?(:VERSION, false)
  ROOT = File.join(File.dirname(File.expand_path(__FILE__)), 'modraup_script_runner') unless const_defined?(:ROOT, false)

  unless defined?(@registered) && @registered
    @registered = true
    main = File.join(ROOT, 'main.rb')
    begin
      require 'extensions.rb'
    rescue LoadError
      nil
    end
    if defined?(SketchupExtension) && defined?(Sketchup) && Sketchup.respond_to?(:register_extension)
      ext = SketchupExtension.new('Claude 面板', main)
      ext.version = VERSION
      ext.creator = 'djayeazy'
      ext.copyright = '2026'
      ext.description = "在 ModraUp 裡和 Claude 對話（使用本機的 Claude Code）。Claude 寫的 Ruby 腳本要由使用者按「執行」才會跑，結果自動傳回。v#{VERSION}"
      Sketchup.register_extension(ext, true)
    else
      load main
    end
  end
end
