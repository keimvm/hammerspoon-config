# 設計

コードを変更する人に向けて、構成、守っている原則、設計判断をまとめます。設定の書き方は [設定ガイド](configuration.md)、用語は [用語集](../CONTEXT.md)、変更後の確認は [検証手順](verification.md) を参照してください。

## 原則

- **入力操作を壊さない。** 設定に問題があれば何も適用せず、一部だけが適用された状態を作らない。副作用より前に Config Preflight を行い、問題は項目の場所とともにまとめて報告する。
- **入力遅延を生まない。** keyDown を常時監視する eventtap は使わず、物理キーの変換は hidutil に任せる。常駐させてよい eventtap はマウスのクリックだけを見るものに限る（クリックで閉じる表示と、Dock Toggle の左クリックの押下・離し）。キー入力やクリックの途中では、応答を待たされる問い合わせ（上限のない AX、アプリやウィンドウのあいまいな検索）をしない。
- **設定と実装を分ける。** 設定は `config.lua` の1か所にまとめ、適用の順序は `init.lua` に明示する。
- **自動検証と実機確認を分ける。** 自動検証が通っても実機確認の代わりにはならない。報告でも区別する。
- **必要になるまで抽象化しない。** 使っていない機能や設定項目は残さない。

## 構成

| パス | 役割 |
| --- | --- |
| `config.lua` | 設定のテーブルを返す。実装は含めない |
| `init.lua` | 起動の順序だけを持つ |
| `modules/preflight.lua` | Config Preflight。各機能の `compile` を呼んで設定を Plan に変換し、問題を集める |
| `modules/report.lua` | 問題を項目の場所（`hotkeys[3].app` など）とともに集め、打ち間違いの候補を出す |
| `modules/reloader.lua` | Safe Reload。`config.lua` の保存を監視し、検証に通った場合だけ再読み込みする |
| `modules/remap.lua` | Input Remap。hidutil の `UserKeyMapping` を設定する |
| `modules/chord.lua` | Chord の解析、Hotkey Identity への正規化、記号での表示 |
| `modules/scope.lua` | Scope の解析、最前面アプリとの照合、範囲の重なりの判定 |
| `modules/hotkeys.lua` | Hotkey の検証と登録、Action の定義、Scope に応じた有効・無効の切り替え |
| `modules/commands.lua` | `run` で呼べる組み込みの Command |
| `modules/apps.lua` | App Name での照合、最前面の判定、非表示。どれもアプリには問い合わせない |
| `modules/ax.lua` | 入力の途中で行う AX の問い合わせに上限を付ける |
| `modules/app_switcher.lua` | App Switcher |
| `modules/input_source.lua` | アプリごとの Input Source の切り替え |
| `modules/frontmost.lua` | 最前面アプリの変化を各機能へ知らせる |
| `modules/dock_toggle.lua` | Dock Toggle |
| `modules/finder_cut.lua` | Finder Cut |
| `modules/palette.lua` | Command Palette |
| `modules/timer.lua` | Timer |
| `modules/ui.lua` | 通知と chooser の見た目と振る舞い |
| `tests/` | fake `hs`（[fake_hs.lua](../tests/support/fake_hs.lua)）で Hammerspoon の API を置き換えた自動テスト |
| `scripts/check` | 自動検証をまとめて実行する |

モジュールは次の向きにだけ依存します。循環させないでください。

```text
init → preflight / reloader / palette / 各機能
reloader → preflight → hotkeys → commands → timer / finder_cut / remap
palette → hotkeys / commands / timer
hotkeys → chord / scope / app_switcher / frontmost
hotkeys / app_switcher / dock_toggle / scope / input_source → apps
dock_toggle / finder_cut → ax
設定を読むモジュール → report、画面に出すモジュール → ui
```

`commands` の `palette` と `reload` だけは、呼ぶ先（`palette`、`reloader`）が `commands` を読み込む側にあるため、実行時に `require` します。

### 起動の流れ

`init.lua` は次の順に処理します。

1. `preflight.load` で `config.lua` を読み込み、設定全体を検証して Plan に変換する。
2. `reloader.watch` で `config.lua` の監視を始める。検証に失敗した場合もここまでは行い、直して保存すれば復旧できるようにする。
3. 検証に失敗していれば、問題を表示して終える。
4. Plan を `remap.start`、`hotkeys.start`、`inputSource.start`、`dockToggle.start`、`palette.use` の順に適用する。
5. `frontmost.start` で最前面アプリの監視を始める。開始時に現在の最前面アプリを知らせるため、購読する機能（Scope つきの Hotkey と Input Source）より後に呼ぶ。
6. 登録できなかった Hotkey があれば報告する。Safe Reload による再読み込みだった場合は、完了を表示する。

### 機能を足すとき

- **Command**: [commands.lua](../modules/commands.lua) の `COMMANDS` に `id`、`label`、`run` を足す。`run = "<id>"` とコマンドパレットの両方で使えるようになる。
- **Action**: [hotkeys.lua](../modules/hotkeys.lua) の `ACTIONS` に、`compile`（検証と変換）、`label`（表示名）、`handler`（実行）を持つ項目を1つ足し、`ACTION_NAMES` と `FIELDS` に名前を加える。
- **設定の項目**: 機能のモジュールに `compile(value, at)` と `start(plan)` を用意し、[preflight.lua](../modules/preflight.lua) の `SECTIONS` に加え、`init.lua` に `start` を足す。`compile` は項目を検証し、`start` がそのまま使える形にして返す。`at:add(...)` で報告した問題は項目の場所つきで表示され、1つでもあれば何も適用されない。
- **アプリを名前で扱う機能**: 設定の名前は `apps.key` でキーにし、起動中のアプリとは `apps.keysOf` か `apps.findRunning` で照合する。`hs.application.get` / `find` は使わない（理由は設計判断を参照）。
- **入力の途中で AX を使う機能**: 要素は [ax.lua](../modules/ax.lua) を通して作り、失敗したら何もせず本来の操作に任せる。

どの場合も `tests/` にテストを足し、[設定ガイド](configuration.md)、[用語集](../CONTEXT.md)、[検証手順](verification.md) を更新します。

## 設計判断

- **設定を `config.lua` に分けた。** Safe Reload で設定だけを読み直して検証するため。`init.lua` は起動の順序だけを持つ。
- **Config Preflight は検証と変換を一度に行い、Plan を返す。** 以前は各機能の `validate` で検証し、`start` や `apply` が同じ設定をもう一度読み解いていた。Hotkey は検証と登録で2回変換し、登録側には「検証済みのはず」という `assert` があった。読み解きが2か所にあると、片方だけを直して検証と適用がずれる。検証に通った結果（Plan）だけを `start` に渡す形に見直し、検証していない設定を適用する経路をなくした。Plan は設定データとは別に作り、設定データは変更しない。
- **Hotkey を1つのリストにまとめた。** どのキーが何をするかを1か所で読め、Hotkey Identity の重複も1か所で検出できる。組み合わせは `"ctrl+i"` のような Chord で書く。
- **Action は1つの表で定義する。** 以前は、検証・表示名・実行のそれぞれが Action の種類で分岐していて、Action を足すには3つの関数をそろえて直す必要があった。Action ごとに `compile`・`label`・`handler` をまとめ、1か所を読めばその Action のすべてがわかるようにした。
- **「特定のアプリでだけ有効」を Scope にした。** `only` / `except` をすべての Hotkey に持たせ、範囲が重ならない同じ組み合わせは許可する。これでアプリごとの使い分けができる。切り替えでは先に無効化してから有効化し、同じ組み合わせが同時に有効にならないようにする。
- **アプリは App Name で指し、表示名とファイル名のどちらでも一致させる。** 以前は、`app` にはファイル名を、`only` / `except` / `inputSource` には最前面アプリの表示名を書く決まりで、表示名は完全一致だった。macOS 付属のアプリは表示名が日本語になり（Terminal は「ターミナル」）、Visual Studio Code は表示名が `Code` のため、項目ごとに書き分ける必要があった。同梱の設定でも `inputSource` の `"Visual Studio Code"` が表示名と一致していなかった。書き方を1つにするため、設定の名前を起動中のアプリの表示名とファイル名（`.app` を除く）の両方と、大文字小文字を区別せずに比べる。
  - 重複の検出（Scope の重なり、`inputSource` の二重指定）は書かれた名前で行う。Config Preflight は環境を調べないため、同じアプリを表示名とファイル名で書き分けた場合は検出できない。
- **起動中のアプリは完全一致で探す。** 以前は `hs.application.get` で探していた。これは bundle ID、名前の部分一致、ウィンドウのタイトルの部分一致の順に探すため、対象のアプリが起動していないと、名前を含む別のアプリ（`Code` に対する Xcode）や、タイトルに名前を含むウィンドウを持つアプリを返すことがあった。その場合、App Switcher は対象を起動せず、別のアプリを切り替えの対象にしていた。タイトルの検索は全アプリのウィンドウを AX で調べるため、未起動のアプリを呼ぶたびに、応答の遅いアプリの分だけ待たされてもいた。そこで `apps.findRunning` が、起動中のアプリを App Name の完全一致だけで探す。最前面のアプリを先に確かめ、Dock に出るアプリを優先する。
  - 実機（起動中のプロセスが 146 個の環境）で1回ずつ計ると、未起動のアプリを `hs.application.get` で探すのに 2.2 秒かかった。以前の App Switcher はこれを2回呼んでから起動していた。`apps.findRunning` は同じ条件で約 6 ミリ秒、起動中のアプリなら 0.5 ミリ秒以下で返す。
  - バンドルを持たないプロセスに `app:path()` を呼ぶと、Hammerspoon 1.1.1 は例外を投げる。起動中のプロセスを順に調べるときは必ず `apps.path` を通す。これは bundle ID のないプロセスには問い合わせず、それでも起きた例外は握りつぶして「パスなし」として扱う。画面を持てないプロセス（`kind` が -1）は、切り替えの対象にならないため調べない。
- **最前面アプリの監視は1つにした。** `frontmost.lua` が application watcher を1つだけ作り、Scope と Input Source に知らせる。
- **Safe Reload を設けた。** `config.lua` を保存すると Config Preflight を行い、通った場合だけ再読み込みする。通らなければ今の状態を保つ。再読み込みの前には `init.lua` と読み込み済みモジュールの構文も確かめる。ファイルの監視は入力に影響しないため、「問題があれば副作用を起こさない」の例外として、検証に失敗しても始める。
  - 構文の確認が全モジュールに及ぶよう、Command が呼ぶモジュール（`timer`、`finder_cut`）も起動時に読み込む。以前は最初に使うときに読み込んでいたため、それまでは構文の確認から漏れていた。
- **Hotkey の登録失敗は、残りを登録してから報告する。** 他のアプリが確保したキーなど、環境による失敗は Config Preflight では防げない。最初の失敗で止めても、その時点で一部は登録済みになるため、すべて試してからまとめて報告する。
  - Scope つきの Hotkey は範囲に入ったときに初めて有効にするため、失敗もそのときにわかる。以前はこの失敗を見ておらず、押しても何も起きない理由がわからなかった。`hs.hotkey` の `enable` は有効にできないと `nil` を返すので、これを確かめて Hotkey ごとに一度だけ知らせる。
- **問題は日本語で表示し、打ち間違いの候補を添える。** Console を開かなくても、画面の表示だけで直せるようにするため。
- **remap は `物理キー = "変換後のキー"` の形にした。** 変換元の重複は構造上書けず、変換の順序も意味を持たないため。
- **コマンドパレットの一覧は設定から作る。** Hotkey の早見表が設定とずれないようにするため。
- **App Switcher の分岐は実機での不具合対応の積み重ね。** Space と Finder まわりの分岐は、実機で見つかった問題への対応として足してきた。整理するときは [app_switcher_test.lua](../tests/app_switcher_test.lua) と [検証手順の App Switcher](verification.md#app-switcher) を必ず通す。主な前提は次のとおり。
  - 候補は Hammerspoon の標準 window filter と同じ subrole に限る。これで補助パネルや Finder のデスクトップを除く。
  - そのうちタイトルのない `AXDialog` などの非 standard window も除く。Zed は最前面のとき、タイトルのない小さな浮動ウィンドウ（`AXDialog`）を同じ Space に出す。これを2つ目の window と数えると、2回押しを待つため隠すのが 0.3 秒遅れていた。standard window はタイトルがなくても候補に残す。
  - Space の所属一覧が空の要素（非表示タブなど）は候補から外す。これは Space 情報の取得失敗とは区別し、取得に失敗した場合は別の Space へ移動しない。
  - ウィンドウ一覧が空でも、メインウィンドウとフォーカス中のウィンドウを確かめてから再表示を要求する。別 Space のウィンドウが一覧に出ないアプリがあるため。
  - 状況の判定（ウィンドウと Space の問い合わせ）を先に済ませ、保留中の非表示は動作の直前に片づける。先に別アプリを隠すと、その結果が対象アプリの判定に混ざりうるため、この順序を保つ。
- **App Switcher は「戻る」と「巡回」を分ける。** 以前は、最前面でないアプリを呼ぶたびに、前回 Hotkey で前面に出したウィンドウの次へ ID 順で進めていた。そのため、隠して再表示すると別のウィンドウが前面に出た。クリックや Dock、⌘H での操作は反映されず、最小化したウィンドウも順番が来ると元に戻された。同じ操作でも経緯によって結果が変わり、Dock から戻した場合とも一致しなかったため、次のように見直した。
  - 他のアプリから戻るときは、アプリのフォーカス中のウィンドウ（macOS が覚えている直前のウィンドウ）を前面に出す。それが候補にない場合は、ウィンドウ一覧の先頭（重なり順で一番手前）を選ぶ。Switcher 独自の「前回の位置」は持たない。
  - 最小化中のウィンドウは、今の Space のウィンドウがすべて最小化されているときだけ戻す。
  - 巡回は、最前面のときに 0.3 秒以内に続けて押した場合だけ行う。順序は ID 順とする。重なり順は前面に出すたびに変わるため、巡回の順序には使えない。前面化の直後は `focusedWindow` が古いことがあるため、連続して押したときは直前に進めた先から数える。
  - 最前面で1回押したときは、続けて押されるかを待ってから隠す。その代わり、今の Space に最小化していないウィンドウが1つしかなければ待たずに隠す。待っている間に別アプリの Hotkey が押されたら、その場で隠してから切り替える。
  - 最前面のアプリが画面上に通常レベルのウィンドウを1つしか出していなければ、AX でウィンドウを調べずにすぐ隠す。数えるときは `hs.window.list`（WindowServer の情報）を使い、アプリには問い合わせない。Zed は最前面の間、ウィンドウ一覧の問い合わせに 0.4〜0.5 秒かかることがあり、それがそのまま隠す遅れになっていたため。画面上のウィンドウが0個か2個以上、または一覧を取得できない場合は、これまでどおり AX で候補を調べる。その代わり、画面上の通常レベルのウィンドウが候補にならない要素1つだけの場合も隠す。
  - 同じ理由で、最前面かどうかの判定と隠す操作にも AX を使わない。Hammerspoon の `app:isFrontmost()` は `AXFrontmost` を読み、`app:hide()` は `AXHidden` を書いてから読み返すため、Zed では1回ごとに 0.4 秒ほど待たされる。最前面かどうかは `hs.application.frontmostApplication()`（NSWorkspace）と pid で比べ、隠すのは AppleScriptObjC から `NSRunningApplication` の hide を呼ぶ（どちらも [apps.lua](../modules/apps.lua)）。AppKit を読み込むと1回 0.02 秒ほどかかるため、クラスは `NSClassFromString` で取る（JXA は `ObjC.import("AppKit")` が必要で遅い）。スクリプトの実行に失敗したときだけ `app:hide()` に戻す。
  - これで Hammerspoon 側の処理は Zed でも Typora と同じ 0.03〜0.05 秒になった。それでも Zed は、前に出した直後に隠すと、隠す要求を受けてから実際に隠れるまで 0.2〜0.4 秒かかることがある。前に出して1秒待ってから隠すと約 0.025 秒で隠れ、修飾キーの有無も関係しなかった。残りは Zed 側の処理と考え、Hammerspoon 側での対策はしていない。
- **Dock Toggle は隠すクリックだけを扱う。** macOS の Dock には最前面アプリを隠す設定がないため、eventtap で左クリックを見る。表示と再表示は Dock 本来の動きに任せる。
  - クリック先は Dock のアプリ要素の `elementAtPosition` で調べ、`systemElementAtPosition` は使わない。後者はカーソルの下のアプリに問い合わせるため、そのアプリが応答しないとすべてのクリックが遅れる。
  - クリック判定中の AX 問い合わせには、それぞれ 0.05 秒の上限を付ける（[ax.lua](../modules/ax.lua)）。上限は要素ごとに設定する必要があるため、Dock・アイコン・最前面アプリ・フォーカス中のウィンドウの各要素に設定し、ウィンドウ判定も AX 属性で行う。上限の設定や属性の取得に失敗したら、クリックを止めず Dock 本来の動きに任せる。Dock だけへの設定では、最前面アプリが応答しない場合の待ち時間を制限できないため。
  - アプリは Dock 項目の `AXURL`（バンドルのパス）で見分ける。Visual Studio Code のように、Dock の表示名とアプリ名（`Code`）が違うアプリがあるため。
  - 隠すと決めたクリックは、押下と離しの両方を止める。押下だけを止めると Dock が押されたままになり、離しだけを止めると長押しのメニューが出る。そのため、最前面アプリのアイコンでは長押しのメニューとドラッグでの並べ替えが使えない。
  - ウィンドウがない、または最小化中のときは隠さず、Dock 本来の動き（新しいウィンドウを開く、元に戻す）に任せる。App Switcher の「今のウィンドウが最前面なら隠す」と判断をそろえるため。
  - 隠す操作は App Switcher と同じ `apps.hide` で行う。以前は `app:hide()` を使っていたが、上に書いたとおり AX の読み書きで Zed では 0.4 秒ほど待たされる。同じアプリを隠す操作が入口によって違う理由はないため、そろえた。
- **Finder Cut は Command と Scope で作る。** 専用の設定項目にせず、`finder-cut` / `finder-paste` を `only = "Finder"` の Hotkey から呼ぶ。キーの割り当てを Hotkey のリストに集め、Hotkey Identity の重複検出とコマンドパレットの早見表をそのまま使うため。
  - Finder にはファイルの切り取りがないため、切り取りは `⌘C` を送ってコピーし、貼り付けを `⌥⌘V`（移動）に変える。ファイルを自分で pasteboard に書かず、Finder のコピーに任せる。
  - 切り取ったかどうかは、コピー後の pasteboard の `changeCount` で覚える。切り取りの後に別のものをコピーすると値が変わり、通常の貼り付けに戻る。Finder のコピーは非同期のため、値が変わるまで短い間隔で待つ（最長 1 秒）。
  - フォーカス中の UI 要素が文字の入力欄（`AXTextField` など）なら、文字の切り取り・貼り付けを送る。AX の問い合わせには Dock Toggle と同じく 0.05 秒の上限を付け、失敗したら通常の操作にする。
  - 送り直すキーは `hs.eventtap.keyStroke` の `application` 引数で最前面アプリへ直接送る。全体へ送ると、自分の `⌘X` / `⌘V` の Hotkey に戻ってしまうため。
  - `⌘V` は Finder では常に Hotkey が受け取って送り直す。切り取った間だけ有効にする方式は、Scope による有効・無効の切り替えと競合するため採らない。
- **chooser が開いているかは chooser に聞く。** 以前は Command Palette と Timer がそれぞれ「開いている」という印を持ち、開閉のたびに書き換えていた。`hs.chooser` の `isVisible` で確かめれば、印が実際の状態とずれることがない。Timer の Tab の Hotkey は、入力画面が閉じているのに押されたら自分を無効に戻す。有効なまま残ると、Tab キーがどのアプリでも使えなくなるため。

### 持たない機能

| 機能 | 理由 |
| --- | --- |
| Command キーの単体押しで英数・かなを切り替える | keyDown を常時監視するため、打ち始めが遅れる。左右 Command を hidutil で英数・かなキーに変換して代替する |
| 項目ごとの `enabled` | 無効にするなら行を消すかコメントアウトすればよく、無効な項目のための検証規則も要らない |
| bundle ID でのアプリの指定 | App Name で足りている。`app` は起動にファイル名を使うため、bundle ID を受け付けると書き方が再び2通りになる |

全面書き直し（2026-10-18、コミット `0bf243a`）より前の構成と、それまでの改善の経緯は Git の履歴にあります。Plan、App Name、`apps.lua`・`ax.lua`・`scope.lua` は、2026-11-16 の再構成で入れました。
