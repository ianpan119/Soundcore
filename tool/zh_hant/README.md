# 建置時轉換繁體中文（臺灣）

這個 fork 在建置時把介面轉成臺灣用語。除了 fork 自己維護的 LiteLLM 檔案，提交的 `lib/` 維持和上游相同，不會因為翻譯而產生合併衝突。合併上游不必另外轉換：共用的建置流程會自動處理。

工具只轉換 `lib/`、`test/` 裡含漢字的 Dart 字串常值，以及 `zh_hant.yaml` 指定的原生檔案。它先批次執行 OpenCC `s2twp`，再套用臺灣用語表。不動註解、字串外的程式碼、純 ASCII 字串、raw 字串、`RegExp(...)` 引數、Map 鍵和索引字串；`keep` 與 `rewrite` 則處理個別例外。iOS 也會在 `Info.plist` 補上允許混合本地化的設定，讓系統介面跟著裝置語言走。

## 預覽與本機建置

先安裝 OpenCC（macOS：`brew install opencc`）。從儲存庫根目錄執行下列指令；`report` 不會寫入檔案。

```sh
cd tool/zh_hant
dart pub get
dart test
dart run bin/zh_hant.dart report --root ../..
```

如要建置繁中版，請回到儲存庫根目錄，建立可丟棄的工作樹。**不要在平常開發的工作樹執行 `apply --force`，也不要提交轉換後的檔案。**

```sh
git worktree add --detach ../Soundcore-zh-hant HEAD
(
  cd ../Soundcore-zh-hant
  flutter pub get
  (cd tool/zh_hant && dart pub get && dart run bin/zh_hant.dart apply --root ../.. --force)
  flutter test
  flutter build ios --release --no-codesign
)
git worktree remove --force ../Soundcore-zh-hant
```

CI 會先測試未轉換的 App，安裝 OpenCC 並測試轉換工具，再於該次 checkout 套用轉換、重跑 App 測試，最後建置未簽名的 iOS IPA。

## 維護用語與例外

- `taiwan_terms.tsv`：每列是「OpenCC 輸出 → 臺灣用語」，中間用一個 Tab 分隔。每個位置優先比對最長的鍵，替換後不再掃描；兩欄填相同文字可防止較短的詞誤配。鍵不可重複，且必須是 `s2t.json` 不會改動的繁體字。
- `zh_hant.yaml` 的 `keep`：用相對路徑和完整字串原文（含引號）保留外部比對值，例如藍牙廣播名稱。找不到會警告。
- `rewrite`：同樣比對完整原文，用 `replacement` 明確指定要改成的字串，優先於 `keep`。找不到會中止；若上游改了講者標籤的正規表示式，請在這裡更新比對原文並重跑測試。
