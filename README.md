# ModraUp Claude 面板

在 ModraUp 側邊面板裡和 Claude 對話，查詢或修改目前開啟的 3D 模型。Claude 寫的 Ruby 腳本會變成卡片，**由你按「執行」才會跑**，結果自動傳回對話。

> 個人製作的非官方外掛，與 Anthropic、ModraUp 無關。介面為台灣繁體中文。

📖 **[使用說明書](docs/使用說明書.md)**｜🛠 **[修改指南：做成自己的版本](docs/修改指南.md)**

## 功能
- **先試算再修改**：會修改模型的腳本先整支試算、全部取消，看過數量再按「同意並正式執行」。
- **動到電腦會警告**：腳本有讀寫檔案、執行程式或連網的寫法時，要按第二次才執行（比對文字，不能保證擋下所有寫法）。
- **存檔、備份、復原**：備份另存帶時間的副本；可整次復原最近一次執行（ModraUp 只能復原最近 100 步）。
- **流程清單**：右欄顯示待辦清單，你和 Claude 改的是同一份 Markdown 檔。
- **旁聊**：另外問問題，不寫進主對話；可拖出成小窗。
- **修圖指示**：依模型檔名自動載入你訂的規則。
- **共用函式庫 `MK`**：樓層、散面分組、牆梁柱樓板分離、三角形併四邊形、圓管整理、疊圖更新等。

## 需求
- macOS（朗讀、複製、開檔使用系統內建指令；沒有在 Windows 測過）
- ModraUp 2026
- 已安裝並登入的 [Claude Code](https://claude.com/claude-code)

## 安裝
1. 先存檔。
2. 從 [Releases](https://github.com/djayeazy/modraup-claude-panel/releases) 下載 `.rbz`。
3. 在 ModraUp 的擴充功能管理員安裝，然後重開 ModraUp。
4. 在 Ruby 控制台輸入 `ScriptRunner.check` 確認版本，再輸入 `ScriptRunner.show` 開面板。

## 資料放在哪裡
外掛使用 `~/Documents/modraup/`，腳本、執行紀錄和對話都存在這裡，請不要把整個資料夾公開。

| 位置 | 內容 |
|---|---|
| `drafts/` | Claude 寫的腳本 |
| `log/` | 執行紀錄 |
| `chat/` | 對話與附件 |
| `data/` | 腳本用 `MK.data` 唯讀讀取的 JSON |
| `MD/修圖指示_通用.md` | 每個模型都載入的規則（自己建立，可省略） |
| `MD/修圖指示_<檔名開頭>.md` | 只給某個模型的規則（可省略） |
| `MD/流程清單_<名稱>.md` | 流程清單 |

## 使用前要知道
- 對話內容、附件，以及面板附上的模型與選取資料會透過 Claude Code 傳給 Claude。
- 整理功能是照作者的模型慣例寫的：樓層是最外層群組，名稱如 `B1F`、`GL`、`01FL`、`RF1`。
- 圓管整理預設只處理三種顏色，請依自己的模型修改 `modraup_script_runner/pipes.rb` 的 `CONFIRMED`。
- 修改模型前請先備份。

## 修改成自己的版本
任何人都可以下載、修改、散布，也可以商用。改完用下面兩行測試與打包（測試需要 Ruby 3 以上，不需要開 ModraUp）：

```bash
ruby --encoding=UTF-8 test/test.rb
```

```bash
python3 build.py
```

常改的地方、改名和並存安裝的做法，請看[修改指南](docs/修改指南.md)。

## 授權
[MIT](LICENSE)。可以自由使用與修改，散布時請保留授權文字；作者不負擔保責任。
