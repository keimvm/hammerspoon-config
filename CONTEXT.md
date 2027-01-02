# Hammerspoon Config

この context は、macOS 上で動く Hammerspoon 設定の操作語彙を定義する。Hotkey と低レベルの入力変換を区別し、設定の意図を読みやすく保つために存在する。

## Language

**Hotkey**:
`config.hotkeys` の1項目。Chord と動作を1つずつ持ち、Hammerspoon に登録される。有効な範囲を持つものは、最前面アプリに応じて有効・無効を切り替える。
_Avoid_: Shortcut, keybinding, Desired Hotkey

**Chord**:
`"ctrl+shift+u"` のように修飾キーとキーを `+` でつないだ表記。Hotkey の組み合わせと `send` の送り先の両方に使う。画面には `⌃⇧U` のような記号で表示する。
_Avoid_: Key combo, shortcut string

**Hotkey Identity**:
Hotkey の重複判定に使う、正規化した Chord（例: `shift+cmd+u`）。修飾キーの別名・並び順・大文字小文字が違っても同じ組み合わせなら同じ Hotkey Identity とみなす。
_Avoid_: Binding key, shortcut id

**Action**:
Hotkey が押されたときの動作。`send`（キー入力を送る）、`app`（App Switcher）、`reservePaste`（貼り付けの予約・解除）、`bringBack`（持ち帰る）、`run`（Command または関数）、`block`（何もしない）の6種類。
_Avoid_: Handler, callback

**Scope**:
Hotkey が有効な範囲。`only` は指定したアプリが最前面の間だけ、`except` は指定したアプリが最前面の間を除いて有効にする。範囲が重ならなければ、同じ Hotkey Identity をアプリごとに使い分けられる。
_Avoid_: Context, condition, App Hotkey Blocker

**App Name**:
設定でアプリを指す名前。アプリのファイル名から `.app` を除いたものを書く。起動中のアプリとは、表示名（メニューバーに出る名前）とファイル名の両方と、大文字小文字を区別せずに完全一致で比べる。`app`、`only`、`except`、`inputSource` で共通。
_Avoid_: App hint, bundle name, process name

**Command**:
`run` で名前を指定して呼べる組み込みの動作（`palette`、`timer`、`reload`、`console`、`finder-cut`、`finder-paste`、`remap-off`）。コマンドパレットにも並ぶ。
_Avoid_: Action（Hotkey の動作の種類を指す）

**Command Palette**:
登録済みの Hotkey と Command を一覧し、選んで実行する画面。一覧は設定から作るため、Hotkey の早見表を兼ねる。
_Avoid_: Launcher, cheat sheet

**Config Preflight**:
副作用を起こす前に `config.lua` 全体を検証し、Plan に変換する処理。問題は項目の場所とともにまとめて返し、1つでもあれば Plan を返さない。設定データは変更せず、アプリの存在などの環境は調べない。
_Avoid_: Validation step, lint

**Plan**:
Config Preflight が検証に通った設定から作る、各機能がそのまま適用できる形。各機能の `start` は Plan だけを受け取るため、検証していない設定は適用できない。
_Avoid_: Parsed config, compiled config, validated config

**Safe Reload**:
`config.lua` の保存を監視し、Config Preflight に通った場合だけ再読み込みする仕組み。通らなければ今の状態を保ったまま問題を表示する。
_Avoid_: Auto reload, hot reload

**Input Remap**:
物理キーを別のキーとして OS に認識させる設定（`config.remap`）。hidutil の `UserKeyMapping` を使い、Hotkey より手前で働く。
_Avoid_: Hotkey, shortcut

**App Switcher**:
`app` の動作。macOS アプリを起動、focus、hide、または window cycle する。他のアプリから戻るときは、直前に使った window（最小化中を除く）を focus する。window cycle は、最前面のときに短い間隔で2回押した場合だけ行う。候補は各 display で現在表示中の Space を優先し、対象 window がないと確認できた場合だけ全 Space を対象にする。Space の取得失敗は window がない場合と区別する。
_Avoid_: App launcher

**貼り付けの予約**:
`reservePaste` で入力欄の本文にピン（📍）を入力し、その位置を覚える。自分で戻って追記しても予約は続く。移動先で `bringBack` を押すと、選んでいるものをコピーし、元の欄に戻って予約したピンだけを置き換える。持ち帰るキーは予約中だけ有効。

**Input Source**:
英数またはかな。`config.inputSource` で、アプリが最前面になったときの切り替え先を指定する。
_Avoid_: layout, input method, keyboard layout

**Dock Toggle**:
`config.dockToggle` で有効にする動作。最前面アプリの Dock アイコンをクリックすると、そのアプリを hide する。表示と再表示は Dock 本来の動きに任せる。
_Avoid_: Dock click, click to hide

**Finder Cut**:
`finder-cut` と `finder-paste` の Command で行う、Finder でのファイルの移動。切り取りはコピーとして行い、そのコピーが pasteboard に残っている間の次の貼り付けを移動（⌥⌘V）に変える。文字の入力欄では通常の切り取り・貼り付けのまま。
_Avoid_: Cut and paste, file cut

**Timer**:
`timer` Command から開始する、同時に1本だけの one-shot countdown。
_Avoid_: Pomodoro, alarm, reminder

## 検証

**Evals**
過去の手戻りやその類例を一時リポジトリで再現し、検証ツールや自動テストが問題を検出できるかを評価する。たとえば意図的に登録を1件落とした場合、起動テストがその漏れを検出すれば評価は合格となる。エージェントに同じ依頼を出し、確認や報告が適切かを採点する評価も含む。
