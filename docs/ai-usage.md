# AI利用状況パネル

「レイアウトを編集」→「パネルを追加」→「AI利用状況」を選び、編集を終えてからパネルの「＋」でアカウントを登録します。同じサービスでも、個人用、仕事用、API組織などを別の名前で登録できます。初期表示はすべてのアカウントで、パネル上部のメニューから1件に絞れます。各カードの右上から設定を編集したり、利用状況の公式画面を開いたりできます。ブラウザ側のログインはScrimの登録とは独立しています。

契約の支払周期と、利用枠の更新周期は別です。サブスクリプションの割合、APIの暦月支出、公式の強制上限、手入力の比較用予算をそれぞれ区別します。数値を取得できない場合にゼロを補わず、取得失敗時は前回値があれば時刻と一緒に表示します。

## サブスクリプション

| サービス | Scrimで表示する内容 | 取得元 |
| --- | --- | --- |
| ChatGPT / Codex | 提供された利用枠ごとの使用率とリセット時刻。実際のログイン先のメールアドレス・プランも表示 | [Codex App Serverのrate limits](https://learn.chatgpt.com/docs/app-server#6-rate-limits-chatgpt) |
| Claude | Claude Codeが返す5時間枠・週次枠。対応するゲートウェイでは支出枠も表示 | [Claude Codeの公式statusLine](https://code.claude.com/docs/en/statusline#rate-limit-usage) |
| Grok | 公式画面の使用率・リセット時刻・追加支出を手入力。個人向けサブスクリプションを読み取る公開APIは確認できず、自動取得は行わない | [Grokの利用枠](https://docs.grok.com/x-subscription/usage-limits)、[GrokアプリのFAQ](https://docs.grok.com/grok/faq)、[Grok Buildのstatus line](https://docs.grok.com/build/features/status-line) |

ChatGPT Plusは月払いでも、支払周期を利用枠のリセットとは扱いません。Plus・Pro・BusinessのChatGPTとCodexは対象機能の枠を共有するため、別々に合算しません。対象機能・クレジットその他の詳細は公式画面で確認してください。 [OpenAIの利用制限ガイド](https://help.openai.com/en/articles/20001625-understanding-chatgpt-and-codex-usage-limits)

### ChatGPT / Codexの設定

Codex CLIをインストールし、Scrimのアカウント追加画面で「ChatGPT / Codex」「サブスクリプション」を選びます。表示名を入力して「ChatGPTでログイン」を押すと、既定のブラウザで公式の認証画面が開きます。完了するとScrimがアカウントを保存して利用状況を取得します。同じ手順で別のアカウントも追加できます。ブラウザが前回と同じアカウントを選んだ場合は、公式画面で切り替えてください。

既存のCLIプロファイルを使う場合は「既存のCodexプロファイルを使う」を開きます。標準プロファイルなら `codex login` でChatGPTにログインしてください。複数のアカウントを分ける場合は、それぞれにCLIの状態ディレクトリを作ってログインし、Scrimの `CODEX_HOME` 欄にも同じパスを指定します。

```sh
mkdir -p "$HOME/.codex-work"
CODEX_HOME="$HOME/.codex-work" codex login
```

認証情報はCodex自身が管理します。Scrimは認証ファイルやブラウザCookieを読みません。ログインにはCLIの `account/login/start`、利用状況の表示には `account/read` と `account/rateLimits/read` を使い、モデルリクエストは送信しません。 [Codexの認証](https://learn.chatgpt.com/docs/auth) · [状態ディレクトリの設定](https://learn.chatgpt.com/docs/config-file/environment-variables)

### Claude Codeの設定

Claude Code CLIと `jq` をインストールし、Scrimのアカウント追加画面で「Claude」「サブスクリプション」を選び、「Claude Codeで接続」を押します。ターミナルで公式Claude Codeのログインを完了し、そのまま起動したClaude Codeで最初の応答を受け取ると、Scrimに利用枠が表示されます。パネルは開いたときと更新ボタンで読み込みます。アカウントの編集画面から同じ接続用セッションを開き直せます。Scrimはアカウントごとに専用の設定フォルダを作り、既存のClaude Code設定や認証情報には触れません。公式ログインはClaude Code自身が行います。

既存のClaude Code設定と出力先を再利用したい場合は「既存のstatusLine出力を使う」を開きます。

アカウントごとに異なるClaude Code環境とJSON出力先を使います。必要な場合は `CLAUDE_CONFIG_DIR` でCLI環境を分けます。対象環境の `settings.json` に、下記の `statusLine` を既存設定とマージし、Scrimには同じJSONの絶対パスを指定します。

```json
{
  "statusLine": {
    "type": "command",
    "command": "/absolute/path/to/scrim/scripts/claude-usage-statusline.sh \"$HOME/.claude/scrim-work-usage.json\""
  }
}
```

スクリプトは `jq` が必要です。利用枠のフィールドだけを出力し、会話やトークンは保存しません。既存のstatusLineを使っている場合は上書きせず、既存コマンドとこのスクリプトの両方に同じJSONを渡す設定にしてください。Claude Codeから対象フィールドが返るのは、対応する契約のセッションで最初のAPI応答があった後です。CLIを使っていない間にライブ取得するものではありません。公式画面にしかないモデル別枠などは、自動取得をオフにすれば手入力できます。 [Claude Codeの設定](https://code.claude.com/docs/en/settings) · [statusLineの利用枠](https://code.claude.com/docs/en/statusline#rate-limit-usage)

## API

| サービス | 必要なキー・対象 | 自動表示する内容 |
| --- | --- | --- |
| OpenAI | 組織のAdmin API key。プロジェクトIDを入れるとそのプロジェクトに絞る | UTC暦月のAPI支出と、同じ組織またはプロジェクトの公式ハード上限（取得できる場合）。アラートの閾値、キー単位の上限、利用ティア上限は含めない |
| Claude | Console組織のAdmin API key。ワークスペースIDは任意 | UTC暦月のAPI支出（割引後・クレジット適用前）。Spend LimitsのConsole向けプレビューにアクセスできる場合は、同じ範囲の有効な月次上限も表示 |
| Grok / xAI | 対象チームのManagement API keyとチームID | UTC暦月の利用コスト、当期の実効後払い上限、前払いクレジット残高。後払い上限は総利用コストと集計対象が異なるので割合を出さない |

- OpenAIではCosts APIと、組織・プロジェクトのハード上限を取得する読み取りAPIを使います。比較用予算は任意で、Scrim内にしか反映されません。 [Costs API](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/costs) · [組織の上限](https://learn.chatgpt.com/api/reference/resources/admin/subresources/organization/subresources/spend_limit/methods/retrieve) · [プロジェクトの上限](https://learn.chatgpt.com/api/reference/resources/admin/subresources/organization/subresources/projects/subresources/spend_limit/methods/retrieve)
- ClaudeではUsage and Cost AnalyticsのコストAPIを使います。集計はリアルタイムではありません。公式上限の取得権限がない場合は、Claude Consoleの値を比較用予算として登録できます。Claude.ai Enterprise席の追加利用上限や、クラウド経由のAPI請求は対象外です。 [Usage and Cost Analytics](https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api) · [Console向け上限のプレビュー仕様](https://platform.claude.com/docs/en/api/http/beta/organization/spend_limits/list)
- GrokではManagement APIの使用量レポートをドルで集計し、後払いのプレビューと前払い残高を別々に読み取ります。使用量レポートのPOSTは読み取り専用です。 [xAI Billing Management API](https://docs.grok.com/developers/rest-api-reference/management/billing)

**会社のChatGPT契約の場合**。会社のChatGPT Business／Enterpriseワークスペースにログインしても、同じ会社のAPI Platform組織の請求権限は自動では付与されません。ChatGPT / Codexの利用枠を見るなら「サブスクリプション」を、OpenAI APIの月次支出を見るなら「API」を選びます。OpenAI公式APIのエンドポイントはScrimで固定しているためURLは不要ですが、API組織のAdmin APIキーは必要です。会社独自のゲートウェイなどはこの接続の対象外です。 [ChatGPT Enterpriseのメンバーシップ](https://help.openai.com/en/articles/8265053-what-is-chatgpt-enterprise) · [ChatGPT Businessの請求](https://help.openai.com/en/articles/8801848)

各管理キーはこのMacのキーチェーンにだけ保存します。自動取得はパネルを表示したとき、その後は表示中に5分ごと、または更新ボタンを押したときに行います。パネルから課金設定、上限、クレジットには変更を加えません。

## 開発時の検証

ビルドした `Scrim` に `--verify-ai-usage` を渡すと、CLIとAPIの固定応答を使って、アカウントの分離・ページ送り・通貨単位・上限の適用範囲を確認できます。実アカウントやキーチェーンには接続しません。
