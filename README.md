# EC-CUBE 運用キット（eccube-kit）

**EC-CUBE 4 を開発から本番まで同じ構成で動かす Docker 環境。** バージョンアップ・セキュリティパッチ・本番の反映・バックアップを 1 コマンドで（旧名 eccube-docker）。

各社 VPS でも AWS でも**同じ手順**でインストールから公開までできる。
リリースを取り出して `bin/init.sh` を打つと開発環境が立ち上がり、そのまま `bin/publish.sh` で公開できる。

## インストール方法

用意するもの: Docker（Mac / Windows は Docker Desktop）、git、ターミナル。**Windows は WSL2（Ubuntu）の中で**打つ。
詳しくは「[必要環境](#必要環境)」。

**1. 最新のリリースを取り出す**（`myshop` は好きな名前でよい）

```bash
curl -fsSL https://github.com/kurozumi/eccube-kit/releases/latest/download/eccube-docker.tar.gz | tar -xz
mv eccube-docker-* myshop && cd myshop
```

**2. 起動する**（配布イメージを引くので、ビルドは要らない）

```bash
bin/init.sh --image=ghcr.io/kurozumi/eccube-kit/ec-cube:4.3-php8.3
```

途中で管理者のパスワードを聞かれる（空のまま Enter なら自動で作り、最後に一度だけ表示する）。終わると、お店と
管理画面の URL が表示される。EC-CUBE と PHP の版は、タグの `4.3` と `php8.3` で選ぶ。

**3. 自分のリポジトリとして始める**（店のコードを GitHub に置くなら。**必ず非公開で**）

```bash
git init -b main && git add -A && git commit -m "eccube-kit から開始"
gh repo create myshop --private --source=. --push
```

店を作るときは、このリポジトリを `git clone` や fork で使わない（理由と細かい選び方は [導入手順](docs/install.md)）。
サーバーでの公開は [はじめての人のための手引き](docs/handbook.md) の「サーバーを整えて公開する」へ。

## 設計方針

- **EC-CUBE 本体はイメージにベイクする**（`docker/php/Dockerfile` の `composer create-project`）。
  リポジトリには含めない。→ **バージョン切替 = イメージ再ビルド**。
- **本体は汚さない**。Git 管理するのは *自分のコードだけ*。名前付きボリューム
  `eccube_app` に展開した本体の上に、必要なディレクトリだけを bind-mount で重ねる。

  | ホスト | → コンテナ | 用途 |
  |---|---|---|
  | `app/Customize/` | `app/Customize` | DI・独自ロジック（開発は rw） |
  | `app/template/` | `app/template` | テーマ・テンプレート上書き（開発は rw） |
  | `app/DoctrineMigrations/` | `app/CustomizeMigrations` | 独自マイグレーション（開発は rw）。本体同梱の `app/DoctrineMigrations` を隠さないため別パスへ載せる |
  | `app/Plugin/` | `app/Plugin` | プラグイン（開発は rw、生成・導入可） |
  | `app/config/eccube/packages/` | 同左（entrypoint がマージ） | monolog / trusted_proxies 等の framework 級設定（常に入る） |
  | `app/config/eccube/optional/` | 同左（`COMPOSE_PROFILES` にあるものだけ） | redis / messenger など、無い環境で壊れる設定 |
  | `html/user_data/` | `html/user_data` | 独自 CSS/JS（本体が自動読込。ec-cube/nginx/caddy へ） |

  アップロード画像（`html/upload`）は bind ではなく**専用ボリューム `eccube_upload`**
  （NFS/EFS に差し替え可）。詳細は「アップロード画像の共有ストレージ」節。

- **本体の migration はイメージの `app/DoctrineMigrations/` に同梱されている**（18 件・
  すべてデータ移行）。ここへホストのディレクトリを直接 bind-mount すると本体分を
  覆い隠してしまうので、*自分で書く* migration はコンテナ内の `app/CustomizeMigrations/`
  へ載せ、両方を doctrine に登録している
  （`app/config/eccube/packages/doctrine_migrations.yaml`）。
  **ホスト側の置き場所は従来どおり `app/DoctrineMigrations/`** で変わらない。

## ディレクトリ

```
.
├── compose.yaml            # base（ec-cube / nginx / db。redis / redis-session / worker は任意: COMPOSE_PROFILES）
├── compose.override.yaml   # 開発用（自動読込: Mailpit・phpMyAdmin・node・rw マウント）
├── compose.prod.yaml       # 本番用（-f で指定。公開層をプロファイルで選択）
├── compose.app.yaml        # 複数ホスト用: app 層のみ（DB/Redis は外部共有を参照）
├── compose.externaldb.yaml # 外部 DB（マネージド DB）を使うとき（bin/setup.sh db が COMPOSE_FILE に足す）
├── AGENTS.md               # お店を運用する人とその AI 向けの指示書（配布物に入る）
├── .env.example
├── .github/workflows/build-image.yml   # CI: GHCR へイメージ build & push
├── app/                    # ← Git 管理する「自分のコード」
│   ├── Customize/
│   │   ├── Command/MailTestCommand.php     # customize:mail-test（メール疎通確認）
│   │   ├── Resource/config/services.yaml   # DI
│   │   └── Session/RawRedisSessionHandler.php   # 任意（optional/redis が有効なときだけ使われる）
│   ├── template/
│   ├── DoctrineMigrations/
│   ├── Plugin/             # プラグイン（開発・ストア導入）
│   ├── config/eccube/packages/   # logging / trusted_proxies など（常にマージ）
│   └── config/eccube/optional/   # redis / messenger（COMPOSE_PROFILES にあるときだけマージ）
│       └── test/messenger.yaml   # テストだけメール同期送信（後述）
├── frontend/               # 独自テーマの Sass ソース
│   ├── package.json        # Dart Sass ビルド定義
│   └── scss/customize.scss
├── html/user_data/         # 独自 CSS/JS（本体が自動読込）
│   └── assets/{css/{customize.css, customize-theme.css}, js/customize.js}
├── html/template/original/ # オリジナルテーマの静的物（bin/theme.sh init が本体から写す）
├── docker/
│   ├── php/{Dockerfile,php.ini,www-pool.conf.tmpl,docker-entrypoint.sh}
│   ├── nginx/{default.conf,lb.conf.example}
│   ├── mariadb/conf.d/eccube.cnf
│   └── caddy/Caddyfile
└── bin/                    # 下の「主なコマンド」と docs/handbook.md。全一覧は bin/*.sh の先頭コメント
```

## 必要環境

- Docker Engine / Docker Compose v2.24 以上（`compose.prod.yaml` で `!override` を使用）
- Mac / Linux のターミナル。**Windows は WSL2（Ubuntu）の中で**使う（`bin/` は bash。PowerShell では動かない）
- DB は MariaDB / MySQL（既定）か PostgreSQL（`.env` の `DB_ENGINE`、版は `MARIADB_VERSION` / `PG_VERSION`）。どちらも同梱、外部 DB も可
- PHP は配布イメージのタグで選ぶ（4.2: 8.1/8.2、4.3: 8.1〜8.3、4.4: 8.2〜8.5）。**土台が変わった日に焼き直され（月曜は全部）、パッチが入る**
- amd64 / arm64 どちらも可

## クイックスタート（開発）

**この環境を配布物として受け取って使う側は [導入手順](docs/install.md) を見ること。**
そちらは `git clone` せず、リリースから**自分のリポジトリ**として始める手順になっている
（clone だと origin が配布元のままで、自分のコードを自分の GitHub で管理できない）。

以下はこのリポジトリ自体を開発する場合。

```bash
git clone <this-repo> eccube-kit && cd eccube-kit
bin/init.sh                       # .env 作成・秘密の生成・build & up（本体を手元でビルド。10 分以上）

# ビルドせずに済ませるなら（数十秒。PHP はタグで選ぶ）
bin/init.sh --image=ghcr.io/kurozumi/eccube-kit/ec-cube:4.3-php8.3
```

| 用途 | URL |
|------|-----|
| フロント | http://localhost:8080/ |
| 管理画面 | http://localhost:8080/<ECCUBE_ADMIN_ROUTE>/ （`bin/init.sh` が `admin-<乱数>` にして表示。ログイン ID `admin`、パスワードは `bin/init.sh` を打ったときに決めたもの。自動で作ったときは最後に一度だけ表示。`.env` には残らない。忘れたら `bin/admin-password.sh`） |
| Mailpit UI | http://localhost:8025/ |
| phpMyAdmin | http://localhost:8081/ |

既定は本番モード（`.env` の `APP_ENV=prod`）。デバッグしたいときだけ `.env` を
`APP_ENV=dev` / `APP_DEBUG=1` にして `docker compose up -d`。

### よく使うコマンド

```bash
bin/init.sh --image=<タグ> # 初回。--image で配布イメージを引く（数十秒。PHP はタグで選ぶ）
bin/setup.sh mail|db|tunnel|backup   # 質問に答えて設定（先に試してから .env に書く）
bin/bootstrap-server.sh user@host /srv/myshop  # サーバーを整える（Docker を入れ、ファイルを送り .env を作る）
bin/deploy.sh              # 自分のコードを反映（退避→メンテ ON→pull→migration→プラグインDB→proxy→キャッシュ→確認→OFF）
bin/console.sh <cmd>       # コンテナの中で bin/console を実行（www-data 固定）
bin/shell.sh               # コンテナの中に入る（www-data 固定。--root で root）
bin/plugin.sh reload       # PHP / 設定を触ったあとのキャッシュ一掃
bin/plugin.sh doctor       # システムエラーが出たときの点検と修復
bin/test.sh <パス>          # テスト（素の phpunit は使わない）
bin/backup.sh              # 5 点セットのバックアップ（DB / 画像 / 管理画面が書いたファイル / .env ×2）
bin/restore.sh <dir>       # 上を戻す。ECCUBE_AUTH_MAGIC が違えば止まる
bin/pull-admin-files.sh    # 本番で管理画面が書いたファイルを手元へ
bin/self-update.sh         # この環境自体を新しいリリースへ（--check で確認だけ）
bin/upgrade.sh <制約> --prod  # EC-CUBE 本体を上げる（データ保持）
bin/theme.sh init|diff     # オリジナルテーマの静的物を本体から写す・本体側の変更を見る
bin/theme.sh install <書庫>  # 買ったテーマを入れる（adopt <コード> で管理画面から入れたものを移す）
bin/healthcheck.sh         # 主要ページの疎通
```

**`bin/console.sh` と `bin/shell.sh` は www-data で実行する。** root で走らせると
`var/cache` と `var/log` に root 所有のファイルができ、php-fpm が書けなくなって
**全ページ 500** になる。手で打つと付け忘れるのでラッパーに固定してある。
root が要るのはパッケージの導入など限られた場面だけで、そのときは `--root`。

## ドキュメント

用途ごとに `docs/` へ分けてある。**README はここまでで、以降は各文書を見ること。**

| 文書 | 中身 |
| --- | --- |
| [はじめての人のための手引き](docs/handbook.md) | **理由を書かない、手を動かすためだけの文書。** 毎日の 3 コマンドと、困ったときの 1 コマンド |
| [導入手順](docs/install.md) | **使う人向けの入口。** 取得から公開まで、そのあとの更新の受け取り方 |
| [カスタマイズ](docs/customize.md) | 本体を汚さずに実装を足す場所。Controller / Entity / テンプレート / 独自 CSS・JS / framework 級設定 / コンテナに入る / migration |
| [バージョン切替 / バージョンアップ](docs/upgrade.md) | 運用中の店舗を上げる手順、切り戻し、プラグインの互換性 |
| [本番デプロイ](docs/deploy.md) | どのサーバーでも同じ手順で公開する |
| [配布と更新](docs/distribute.md) | この環境を人に渡し、更新を届ける。**環境の更新と本体の更新は別物** |
| [取り込み](docs/import.md) | キットに載っていない店を調べて移す（`bin/import.sh`。診断・流し込み・本番の切り替え） |
| [バックアップ / 復元](docs/backup.md) | DB と画像の保全。**バージョンアップの前に必ず取る** |
| [データを失わないために](docs/data-safety.md) | **`down` と `down -v` の違い**、消えるコマンド、消したときの復旧 |
| [大規模アクセス / スケール](docs/scale.md) | 1台で捌く → 状態を外へ出す → 複数ホスト。セッション共有・画像共有・LB・メールの非同期化 |
| [負荷試験](docs/loadtest.md) | 何 PV/秒まで耐えるか・どこが先に詰まるかを測る（`bin/loadtest.sh`、k6） |
| [監視 / 可観測性](docs/monitoring.md) | ログの見方と死活監視 |
| [セキュリティ対策](docs/security.md) | EC-CUBE 公式のセキュリティ対策ガイドラインとの対応。WAF・国の制限・管理画面の IP 制限と 2 段階認証・不審な兆候が見えたら |
| [ユニットテスト](docs/testing.md) | `bin/test.sh` の使い方と、素の phpunit を使ってはいけない理由 |
| [IDE の設定](docs/ide.md) | PhpStorm でコード補完を効かせる |

## ライセンス

**Apache License 2.0**（[LICENSE](LICENSE)）。商用・受託・再配布を含めて自由に使えます。

- `app/` の下のファイル（EC-CUBE の中で動く PHP と設定）だけは、EC-CUBE（GPL-2.0）のクラスを継承・包むので、
  EC-CUBE に合わせて **GPL-2.0-or-later**（[LICENSE-GPL](LICENSE-GPL)）です。

### EC-CUBE 本体は対象外

上のライセンスが及ぶのは**このリポジトリのファイル**（`bin/` `docker/` `compose*.yaml`
`docs/` など）だけです。EC-CUBE 本体はここには含まれず、ビルド時に Packagist から取得します。
**本体は一切改変していない**ので、配布イメージに含まれる EC-CUBE は EC-CUBE 自身の
ライセンス（GPL または商用のデュアルライセンス）がそのまま適用され、ソースもイメージの
中にそのまま入っています。

## 注意

- **`app/Customize/` と `app/template/` は空にできない**。EC-CUBE 本体の設定が
  `app/Customize/{Controller,Entity,Resource/locale}` や `app/template/{default,admin,…}`
  の存在を前提にしており、bind-mount で空ディレクトリを重ねると本体既定を隠して起動に
  失敗する。そのため本リポジトリは EC-CUBE 既定と同じ空スケルトン（`.gitkeep`）を同梱している。
- bind-mount した `app/*` はホストの uid で所有される。Linux で `make:migration` 等が
  権限エラーになる場合は、当該ディレクトリを www-data(uid 33) が書けるようにする。
