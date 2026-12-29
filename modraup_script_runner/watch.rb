# 結構異常提示：最外層的樓層群組變少，或突然多出大量散面（例如樓層群組被炸開）。只查詢。
module ScriptRunner
  class Watch
    LOOSE = 1000

    attr_reader :text

    def initialize
      @text = ''
    end

    # 物件數沒變就沿用上次結果；force 用在腳本執行後與送出訊息前
    def check(force = false)
      m = Sketchup.active_model
      return @text = '' unless m
      key = m.path.to_s
      n = m.entities.length
      return @text if !force && key == @key && n == @n
      now = Kit.floors.map { |e| Kit.name(e) }.uniq
      loose = Kit.faces(m.entities).size
      base(now, loose) unless key == @key
      @key = key
      @n = n
      @now = [now, loose]
      @floors |= now
      @loose = [@loose, loose].min
      gone = @floors - now
      more = @floors.empty? ? 0 : loose - @loose
      out = []
      out << "最外層少了樓層群組 #{gone.join('、')}" unless gone.empty?
      out << "最外層多了 #{more} 片散面" if more >= LOOSE
      @text = out.empty? ? '' : "#{out.join('，')}。可能有群組被炸開，請確認或復原。"
    rescue StandardError
      @text = '' # 提示出錯不可影響面板
    end

    # 使用者確認過，改以目前狀態為準
    def dismiss
      base(*@now) if @now
      @text = ''
    end

    private

    def base(floors, loose)
      @floors = floors
      @loose = loose
    end
  end
end
