# Tally

macOSメニューバー常駐ツール。Zoom / Google Meet / Microsoft Teams / Webex で**通話中になると自動でSlackステータスを切り替え**、終わるとクリアする。

名前の由来はテレビ放送の「タリーランプ」（撮影中に点く赤ランプ）。

## 仕組み

通話中シグナルを以下のいずれかで検知:

- **カメラ使用**: macOSのカメラ使用状態を監視
- **ミーティング窓**: Zoom `Zoom Meeting` ウィンドウ / Teams 通話ウィンドウタイトル / Webex 通話ウィンドウ
- **ChromeタブURL**: `meet.google.com/xxx-xxxx-xxx`（通話中URL）/ Teams web の通話中URL

検知 → Slack `users.profile.set` API で絵文字+テキストを設定。アプリごとに分けられる。

## 必要なもの

- macOS
- [Hammerspoon](https://www.hammerspoon.org)
- Slack User OAuth Token（`users.profile:write` スコープ）

## インストール

```bash
# 1. Hammerspoon
brew install --cask hammerspoon

# 2. 本リポジトリをクローン
git clone https://github.com/toshizumi/tally.git ~/src/tally

# 3. ~/.hammerspoon にシンボリックリンク
ln -s ~/src/tally/tally.lua                 ~/.hammerspoon/tally.lua
ln -s ~/src/tally/tally_config.lua.example  ~/.hammerspoon/tally_config.lua.example

# 4. 設定ファイルをコピーしてSlackトークンを書く
cp ~/.hammerspoon/tally_config.lua.example ~/.hammerspoon/tally_config.lua
chmod 600 ~/.hammerspoon/tally_config.lua
$EDITOR ~/.hammerspoon/tally_config.lua
```

## init.lua への追加

`~/.hammerspoon/init.lua` に以下を追記:

```lua
local tally = require("tally")
tally.start()
```

## Slack User OAuth Token の取得

1. https://api.slack.com/apps で **Create New App** → From scratch
2. **OAuth & Permissions** → **User Token Scopes** に `users.profile:write` を追加
3. **Install to Workspace**
4. **User OAuth Token** (`xoxp-...`) をコピーして `tally_config.lua` の `slackToken` に貼る

## macOSの権限

Hammerspoon初回起動時、システム設定で以下を許可:

- **アクセシビリティ** → Hammerspoon
- **オートメーション** → Hammerspoon → Google Chrome / System Events

カメラの使用権限は不要（`isInUse()` は使用状態の問い合わせのみ）。

## メニューバー表示

- 🟢 待機中
- 🔴 通話中（クリックで判定アプリ名表示）
- ⏸ 一時停止中

クリックメニューから **一時停止 / 再開 / 設定再読込 / 終了** が可能。

## 設定例

`tally_config.lua`:

```lua
return {
    slackToken = "xoxp-...",
    statusByApp = {
        zoom  = { emoji = ":headphones:",         text = "Zoom中" },
        meet  = { emoji = ":movie_camera:",       text = "Meet中" },
        teams = { emoji = ":office:",             text = "Teams中" },
        webex = { emoji = ":telephone_receiver:", text = "Webex中" },
    },
    defaultStatus = { emoji = ":phone:", text = "通話中" },
}
```

## 既知の制約

- ブラウザは **Chrome のみ**（Safari / Edge / Arc は対象外）
- 既存の手動ステータスを上書きする（通話終了時にクリア）
- マイクのみの状態は直接検知しない。ただし通話中ウィンドウが出るアプリ（Zoom / Teams native / Webex）はカメラOFFでも検知可能
- ポーリング間隔3秒、検知遅延は最大3秒程度

## トラブルシュート

Hammerspoon **Console** メニューから `[tally]` プレフィックスのログを確認。

- `slackToken 未設定` → 設定ファイルのトークンが空
- `Slack API HTTP 401` → トークン無効/期限切れ
- `Slack API error: missing_scope` → User Token Scope に `users.profile:write` が無い

## ライセンス

MIT
