# AGENTS.md — この場所で作業する AI へ

ここは **EC-CUBE 4 のお店を Docker で動かすための環境**（EC-CUBE 運用キット / eccube-kit。旧名 eccube-docker）です。お店のコードは
このリポジトリに、EC-CUBE 本体はイメージの中にあります。**本体（`/var/www/html` の `src/` や
`vendor/`）は編集しません。** 直す場所は `app/`（PHP・テンプレート・プラグイン）と `html/user_data/`
（CSS / JS）だけです。

## まず読むもの

- `docs/handbook.md` … 手順だけ。毎日の 3 コマンドと困ったときの 1 コマンド
- `docs/install.md` … 初回の導入から公開まで
- 迷ったら `bin/<コマンド>.sh --help`（全部のコマンドが自分の説明を出します）

## 初回

```bash
bin/init.sh --image=ghcr.io/kurozumi/eccube-kit/ec-cube:4.3-php8.3   # これだけ。.env を作り、パスワード類を生成し、空いているポートを選び、起動して、終わるまで待つ（初回は数分）
```

端末から打つと、途中で管理者のパスワードを聞かれる（空のまま Enter で自動生成）。**AI が打つ（端末でない）と
自動生成になり、パスワードは最後に一度だけ表示される。その場で人に伝える。`.env` には残らない**（忘れたら人が
`bin/admin-password.sh`）。終わると **お店の URL・管理画面の URL（`admin-<乱数>`）・ログイン ID** が表示される。ポートは 8080 が使われていれば自動で別の番号になるので、
表示された URL を使う。Docker が無い・動いていないときは、その旨と入れ方が表示される。

## 毎日

```bash
bin/plugin.sh doctor                     # おかしいときは、まずこれ（日本語で理由が出る）
bin/admin-password.sh                    # 管理者のパスワードを忘れたとき（人が端末で打つ）
git add -A && git commit -m "何を直したか" && git push   # 控えを送る（管理画面が作ったページや CSS も含めて全部。.env は .gitignore が除く）
bin/deploy.sh --remote=<host>:<path>     # サーバーに反映（退避 → メンテ ON → pull → migration → 確認 → OFF）
```

サーバーでは毎朝 `bin/security.sh check`（不審な管理者・ログイン・会員・注文・書き換えられたファイルを挙げる）。
**侵入を疑ったら `bin/security.sh close`**（閉じて控えを取る。調べ終わるまで開けない。`docs/security.md`）。

## 公開（本番）

サーバーを整えるのは手元から: `bin/bootstrap-server.sh user@host /srv/myshop`（Docker を入れ、
ファイルを送り、.env を作る）。サーバーに git は要らない。以後は `--remote=user@host:/srv/myshop` を
付けて `setup.sh` / `publish.sh` / `deploy.sh` を手元から打つ。
メールは `bin/setup.sh mail`、ドメインは `bin/setup.sh tunnel`、バックアップは `bin/setup.sh backup`、
DB を外に出すなら `bin/setup.sh db`（どれも質問に答える → 先に試す → 通れば .env に書く。人に答えてもらう）。
そのあと `bin/publish.sh`。既定のパスワード・管理者が `password` のまま・メール未設定なら**止まります**。
それは正しい挙動です。無理に通さないでください（`FORCE_PUBLISH=1` は人が決めること）。

## 外部ライブラリ

`app/Customize/composer.extra.json` に書いてから `docker compose up -d`。
**コンテナの中で `composer require` しただけにしない**（`vendor` はボリュームの中で、
`bin/upgrade.sh` が作り直すと消える）。

## 絶対にやらないこと

- **本番で `bin/reset.sh`・`bin/switch-version.sh`・`docker compose down -v` を打たない。**
  DB・画像・セッションが消え、戻せません。上げたいだけなら `bin/upgrade.sh <制約> --prod`
- **`.env` と `.env.app` を git に入れない**（全パスワードの鍵 `ECCUBE_AUTH_MAGIC` が入っている）
- **`bin/publish.sh` / `bin/upgrade.sh` / `bin/restore.sh` / `bin/self-update.sh` を人の確認なしに実行しない。**
  外に出る・データを入れ替える操作です。確認プロンプトに自動で y を流さない
- **`app/template/` に本体のテンプレートを丸ごと写さない。** 直すファイルだけ置く
  （丸ごと写すと本体を上げても古いほうが勝ち続ける）
- **テーマを管理画面（テンプレート管理 → アップロード）から入れない。** `bin/upgrade.sh` で CSS と画像が消える。`bin/theme.sh install <書庫>` で入れる（入れてしまったものは `bin/theme.sh adopt <コード>`）
- キャッシュの組み立て（`bin/plugin.sh reload` / `doctor`）を途中で止めない。全ページ 500 になる
- 出力が長いコマンドをパイプで切らない（`| tail` 等）。コンテナの中の php が止まる

## 分からないとき

`docs/` に全部あります（`customize.md` 直す場所、`upgrade.md` 上げ方、`backup.md` 控え、
`data-safety.md` 消える操作、`deploy.md` 公開、`scale.md` 大きくするとき、`security.md` セキュリティ対策と
不審な兆候が見えたときの手順）。
`CLAUDE.md` は **この環境自体を保守する人向け**の細かい記録で、お店の運用には要りません。
