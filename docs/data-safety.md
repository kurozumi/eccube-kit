# データを失わないために

**このリポジトリで最も取り返しがつかないのは、DB とアップロード画像を消すことです。**
どのコマンドが何を消すのか、消してしまったときに何が頼りになるのかをまとめます。

---

## `down` と `down -v` の違い

```bash
docker compose down        # コンテナを消すだけ。ボリュームは残る
docker compose down -v     # ★ボリュームごと消す
```

**`-v` を付けなければデータは消えません。** 誤って `down` しただけなら、
`docker compose up -d` で元どおり動きます。

| 中身 | 置き場所 | `down` | `down -v` | サーバーごと失ったら |
| --- | --- | --- | --- | --- |
| **受注・会員・商品**（DB） | ボリューム `db_data`（PostgreSQL は `pg_data`） | 残る | **消える** | **消える** |
| **アップロード画像** | ボリューム `eccube_upload` | 残る | **消える** | **消える**（NFS/EFS に出していれば残る） |
| セッション（`redis` 有効時） | ボリューム `redis_session_data` | 残る | 消える | 消える |
| セッション（既定） | `eccube_app` ボリュームの `var/sessions` | 残る | 消える | 消える |
| EC-CUBE 本体・vendor | ボリューム `eccube_app` | 残る | 消える | 消える |
| **独自コード**<br>`app/Customize` `app/template` `app/DoctrineMigrations` | **ホストのファイル**（bind mount） | 消えない | **消えない** | Git にあれば残る |
| **プラグイン** `app/Plugin` | **ホストのファイル**（bind mount） | 消えない | **消えない** | プラグインごとの git か backup にあれば残る |
| **独自 CSS/JS** `html/user_data` | **ホストのファイル**（bind mount） | 消えない | **消えない** | Git にあれば残る |

**自分で書いたものは Docker の操作では消えません。** bind mount なので、実体は
ホスト側の Git 管理下にあります。

**本体は消えても困りません。** `eccube_app` は再ビルドで戻ります。プラグインの実体は
`app/Plugin` に残りますが、**このリポジトリの git には入りません**（プラグインごとの git か、
`backup.sh` の `admin-files.tar.gz` で運ばれます。買ったプラグインは backup にしかありません）。

**本当に危ないのは DB と画像の 2 つだけ**です。この 2 つはバックアップでしか戻せません。

---

## 引っ越しで消えるもの

`down -v` を打たなくても、**別のサーバーへ移すときに落ちるもの**がある。
管理画面がディスクに書いたファイル、コンテナ内の `.env`、そして**ホストの `.env`**。
DB と画像だけ持っていくと、`dtb_page` には行があるのに twig が無くて、
そのページだけ 500 になる。**`.env` の `ECCUBE_AUTH_MAGIC` を持っていかないと、
DB を戻しても誰もログインできない**（全パスワードのハッシュの鍵）。
一覧と対処は [バックアップ / 復元](backup.md) の「原則」。

## 消えるコマンド

| コマンド | `-v` | 何が起きるか |
| --- | --- | --- |
| `docker compose down` | なし | コンテナだけ消える。**データは無事** |
| `docker compose down -v` | **あり** | **DB・画像・セッションが消える** |
| `bin/reset.sh` | **あり** | DB を初期状態へ戻すのが目的。**本番で打ってはいけない** |
| `bin/switch-version.sh` | **あり** | 別バージョンをまっさらに立て直すのが目的。**名前から想像しにくいが本番では厳禁** |
| `bin/upgrade.sh` | なし | 本体ボリュームだけ個別に作り直す。**DB と画像は残す** |

**バージョンを上げたいだけなら `bin/upgrade.sh <制約> --prod`** です。
`switch-version.sh` はバージョンアップツールではありません。

### 本番では止まります

`bin/reset.sh` と `bin/switch-version.sh` は、**稼働中のスタックが本番構成
（`compose.prod.yaml`）なら対話の確認では通しません。**

```
[reset.sh] エラー: 稼働中のスタックは**本番構成**です（compose.prod.yaml）。
[reset.sh] 本番のデータを消そうとしています。

  本当に消すなら、プロジェクト名を渡して実行してください:
    CONFIRM_DESTROY=eccube-prod bin/reset.sh
```

判定は稼働中のコンテナに残る `com.docker.compose.project.config_files` ラベルを
見ています。**コンテナが停止していると判定できない**ので、そのときは
「判定できません」と出したうえで通常の確認に進みます。

### 消す前に退避します

**`down -v` の前に、いまの DB・画像・管理画面が書いたファイルを `backups/<日時>-before-reset/`
（`-before-switch-version/`）へ退避します。取れなければ何も消さずに止まります。** 消したあとで
「やっぱり要った」となったら、`bin/restore.sh backups/<日時>-before-reset` で戻せます。

スタックが止まっていると DB に繋がらず退避が取れないので、止まります（止まっている本番で打っても、
退避の無いまま消えることはありません）。`docker compose up -d db` してからやり直してください。
消えてよいと分かっているときだけ、`DESTROY_WITHOUT_BACKUP=<プロジェクト名>` で退避を飛ばせます。
このプロジェクトのボリュームが 1 つも無い（一度も起動していない）ときだけ、消えるものが無いので取りません。
外部 DB の店でも、画像などのボリュームがあれば取ります。ボリュームの一覧を取れなかったときは、何も消さずに止まります。

---

### 本番の反映（deploy）では、列が消える更新も止まります

`bin/deploy.sh` は、先に DB と画像を退避してから反映します。そのうえで、プラグインの更新に
**DB の列やテーブルの削除・名前の変更**が混じっていたら、その更新を打たずに止まります（メンテナンス表示のまま）。
止まったら、プラグインを前の版に戻してもう一度反映すれば、データはそのままで開きます。
データが消えてよいと確かめたときだけ、`DEPLOY_ALLOW_DROP=<プロジェクト名>` を付けて反映します。

**自分で書いた migration（`app/DoctrineMigrations`）の中身までは見ません。** 書いたとおりに打つので、列やデータを
消す migration は、テスト環境で確かめてから本番へ出してください。

---

## DB のパスワードを変える

`.env` の `DB_PASSWORD` / `DB_ROOT_PASSWORD` が初期値のままでも、**データを残したまま変えられます。**
`docker compose down -v` は要りません（打つと注文も会員も消えます）。`.env` だけを書き換えると DB に繋がらなく
なるので、DB の側から先に変えます。起動し直すまで店が開かなくなるので、お客さんの少ない時間に。

```bash
bin/backup.sh                       # 先に退避
new="$(openssl rand -hex 16)"; new_root="$(openssl rand -hex 16)"
# 途中で画面を閉じても分からなくならないように、DB を変える前に新しい .env を作っておく
mkdir -p var; ( umask 077; sed -e "s|^DB_PASSWORD=.*|DB_PASSWORD=${new}|" -e "s|^DB_ROOT_PASSWORD=.*|DB_ROOT_PASSWORD=${new_root}|" .env > var/env.new )
```

MariaDB / MySQL（既定）:

```bash
new="$(sed -n 's/^DB_PASSWORD=//p' var/env.new)"; new_root="$(sed -n 's/^DB_ROOT_PASSWORD=//p' var/env.new)"
docker compose exec -T -e NEW="$new" -e NEW_ROOT="$new_root" db sh -s <<'EOF'
MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -uroot <<SQL
ALTER USER '$MYSQL_USER'@'%' IDENTIFIED BY '$NEW';
ALTER USER IF EXISTS 'root'@'%' IDENTIFIED BY '$NEW_ROOT';
ALTER USER 'root'@'localhost' IDENTIFIED BY '$NEW_ROOT';
SQL
EOF
```

PostgreSQL（`DB_ROOT_PASSWORD` は使っていないので、`.env` の値だけ変わります）:

```bash
new="$(sed -n 's/^DB_PASSWORD=//p' var/env.new)"; new_root="$(sed -n 's/^DB_ROOT_PASSWORD=//p' var/env.new)"
docker compose exec -T -e NEW="$new" db sh -s <<'EOF'
psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "ALTER USER \"$POSTGRES_USER\" PASSWORD '$NEW'"
EOF
```

**エラーが出ていないことを確かめてから**、`.env` を合わせて起動し直します。

```bash
cp -p .env .env.bak && cat var/env.new > .env
bin/publish.sh                      # 本番。開発なら docker compose up -d
```

開くことを確かめたら `.env.bak` と `var/env.new` を消し、新しい `.env` の控えを取ります。

---

## 消してしまったら

**`down -v` を取り消す方法はありません。** ボリュームは即座に削除されます。
頼りはバックアップだけです。

```bash
bin/restore.sh backups/20260721-040000
```

`restore.sh` は戻す前にいまの状態を `backups/<日時>-before-restore/` へ退避し、途中で失敗したら
そこから元に戻します（[バックアップ](backup.md)「戻す前に、いまの状態を退避する」）。

**`bin/plugin.sh remove` も、消す前に退避します。** 消えるもの（プラグインの表と列、コミット・push
していない作業）を見せてコードを打たせ、DB を含めて `backups/<日時>-before-plugin-remove/` へ退避して
から uninstall します。フォルダは消さずに `var/removed-plugins/<Code>-<日時>/` へ移します（.git ごと）。
uninstall が失敗したら、ファイルは消さずに止まります。

だから、次の 2 つは**運用を始める前に**済ませてください。

### 1. 定期的に取る

```
0 4 * * * cd /path/to/myshop && bin/backup.sh >> var/backup.log 2>&1
```

`bin/backup.sh` は DB を `mysqldump --single-transaction` で**無停止**で取り、
画像を tar.gz に固めます。世代は既定 7 で、`BACKUP_KEEP` で変えられます。

### 2. サーバーの外へ出す

**同じディスクに置くだけでは、サーバーを失ったときに一緒に消えます。**

```
0 4 * * * cd /path/to/myshop && bin/backup.sh >> var/backup.log 2>&1
15 4 * * * rclone sync /path/to/myshop/backups remote:eccube-backups
```

保存先を直接外部にすることもできます。

```bash
BACKUP_DIR=/mnt/nas bin/backup.sh
```

### 3. 戻せることを試しておく

**取れていることと戻せることは別です。** ステージングで一度
`bin/restore.sh` を通しておくと、いざというときに手が止まりません。

---

## よくある勘違い

**「`down` したらデータが消えた」** — `-v` が付いていたはずです。素の `down` では
消えません。まず `docker volume ls` で残っているか確かめてください。

**「`switch-version.sh` はバージョンアップだと思っていた」** — 違います。
まっさらに立て直すツールで、**受注も会員も消えます。** 上げるのは `upgrade.sh` です。

**「画像は DB に入っている」** — 入っていません。`eccube_upload` ボリュームです。
DB のダンプだけ取っていても画像は戻りません。`bin/backup.sh` は両方取ります。

**「Git にあるから大丈夫」** — 大丈夫なのはコードだけです。**受注・会員・画像は
Git にありません。**

---

[← README へ戻る](../README.md)
