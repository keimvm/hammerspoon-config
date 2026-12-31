## 作業の入口

- 利用手順とファイル・文書の一覧は [README.md](README.md)、構成・原則・設計判断は [docs/design.md](docs/design.md)、用語は [CONTEXT.md](CONTEXT.md) を参照してください。
- 設定値は `config.lua`、起動の順序は `init.lua`、機能の実装は `modules/`、自動テストは `tests/` にあります。
- 設定の変更方法は [docs/configuration.md](docs/configuration.md) にまとめています。現在の割り当ては `config.lua` を確認してください。
- 最初に `git status --short` と差分を確認し、手元の設定と依頼の変更を分けてください。実機が読むディレクトリでは `config.lua` の変更を保存すると Safe Reload が働きます。別の worktree での変更は、普段の Hammerspoon に反映されません。
- 入力の不具合、検証の失敗、手元とコミット対象の違いを調べるときは [hammerspoon-verify](.agents/skills/hammerspoon-verify/SKILL.md) を参照してください。

## 変更と検証

- 設定と実装の役割を保ち、変更対象の既存コードとテストを確認してから作業してください。
- 不具合は変更前に再現し、既存の失敗と区別してください。変更後はルートで `./scripts/check` と `git diff --check` を直接実行してください。未追跡の実装ファイルは検証全体を不合格にします。検証だけが目的なら Git の状態を変えず、テスト結果と追加漏れを分けて伝えてください。
- コミットを依頼されたら、対象だけをステージし、`git diff --cached` と `./scripts/check --staged` で実際に渡す内容を確認してください。
- 動作を変えた場合は [docs/verification.md](docs/verification.md) の該当項目を実機で確認し、自動検証と実機確認の結果を分けて報告してください。実機確認ができなければ、その範囲を明記してください。
- 利用方法や設定を変えた場合は、対応する文書も更新してください。概念を名付けるときは `CONTEXT.md` の用語を使い、足りなければ用語集に加えてください。
- 設計判断を変える場合は、どの判断をなぜ見直すのかを [docs/design.md](docs/design.md) に残してください。
