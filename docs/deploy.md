# 本番デプロイ

どのサーバーでも同じ手順で公開する。**すでに動いている本番を上げる場合は [バージョンアップ](upgrade.md)。**


すでに動いている本番を**新しいバージョンへ上げる**場合は、この節ではなく
「[バージョン切替 / バージョンアップ](upgrade.md)」を見ること。
`bin/publish.sh` は起動するだけで、本体コードの入れ替えと migration は行わない。


## サーバーを整える（手元から）

```bash
bin/bootstrap-server.sh user@host /srv/myshop      # Docker を入れ、店のファイルを送り、.env を作る
bin/setup.sh mail --remote=user@host:/srv/myshop   # メール（先に 1 通試す）
bin/publish.sh --remote=user@host:/srv/myshop      # 公開
```

サーバーを借りるところ（AWS・Google Cloud・VPS の画面の操作、SSH とファイアウォールの固め方、鍵を置かない
バックアップの置き場）は、紹介サイトの [本番サーバーを用意する](https://eccube-kit.a-zumi.net/server) に初めての人向けに書いてある。

`bootstrap-server.sh` は Ubuntu / Debian の VPS を想定（Docker は get.docker.com の手順で入れる。
**パスワード無しで** sudo が使えること。SSH 越しに打つので、パスワードを聞かれると止まる。AWS・Google Cloud の
既定のユーザーはそうなっている。VPS で `adduser` したユーザーは `/etc/sudoers.d/` に `NOPASSWD` を足す）。**サーバーに git も GitHub の鍵も置かない。** 店のファイルは手元から rsync で
送り、以後の反映も `bin/deploy.sh --remote=…` が手元から送る（**push モード**。サーバーに `.git` が
あれば今までどおり向こうで `git pull` する **pull モード**。`--push` / `--pull` で強制できる）。
push モードの送り方は 3 段:

1. **送る前に、サーバーの管理画面が直したファイルを見る。** `app/template` と `html/user_data` を、これまでに出した版
   （サーバーの `var/deploy.log` の最後に成功した sha と、そのあとに始めた deploy の sha。失敗した deploy もファイルは
   入れ替えていることがある）と、いま送るもの（手元の追跡しているファイルのいまの中身）の両方と中身で比べ、
   「どの出した版とも違っていて、送ると手元の版で上書きされる」ものがあれば**何も送らずに止まる**。サーバーに
   つながらず確かめられないときも止まる。`bin/pull-admin-files.sh` で取り込み（向こうが出した版のままのファイルは
   取り込まない。手元で直してまだ出していないものを、向こうの古い版で上書きしないため）、
   commit・push してから出し直す（取り込まずに上書きするなら `DEPLOY_OVERWRITE_ADMIN=<プロジェクト名>`）。
   「出した版」の記録は `bootstrap-server.sh` も残す（送った版。コミットしていない変更も送ったときは残さない）。
   記録が無いサーバーでは、手元と違うものを全部挙げる（手元で直しただけのものも入るので、取り込んだら `git diff` で確かめる）。
   サーバーに git が無いので、pull モードの「コミットされていない変更」の知らせはこちらでは出ない。v1.0.25 までは
   見ずに送っていて、管理画面で直したページ・ブロック・メールの文面・CSS が黙って上書きされた。開発/検証サーバーは止めずに注意だけ
2. **`bin/` と `docker/php/`（イメージの材料。`--rebuild` の build は入れ替えの前に走る）だけ先に置き、ほかは置き場（`var/deploy-incoming/<日時>/`）へ送る。** 変わっていないファイルは
   いまのものへハードリンクするので、送るのは差分だけ。お店のファイルはまだ変わらない
3. **向こうの deploy.sh がメンテナンス表示を立てて退避を取ってから入れ替える。** 上書きする前のファイルは
   `var/deploy-prev/<日時>/` に残る。v1.0.25 までは先に直接送っていたので、退避（`backups/<日時>-before-deploy/`）に
   入るのが送ったあとのファイルになり、`restore.sh` で出す直前に戻せなかった。メンテナンス表示より前に、
   新しいテンプレートが古い DB のまま見えてもいた

手元の `.env` に `ECCUBE_IMAGE` があればサーバーにも書く（配布イメージを pull するだけで済む。
無いとサーバーで build するので 10 分以上かかる）。

## 誰が・何を・どうやって本番へ出すか

エンジニアが直し、担当者が承認して、本番へ出す。この 3 つを**別の人が別の場所で**やる前提で、
壁を 3 枚置いてある。どれか 1 枚が無くても残りは効く。

```
 エンジニア ──(PR)──▶ GitHub の main ──(git pull)──▶ 担当者の手元 ──(bin/deploy.sh --remote)──▶ 本番
             承認が無いと         main の先頭と同じ           プロジェクト名を打つ
             入らない ①          ものしか送れない ②          記録が残る ③
```

| 壁 | 止めること | 入れ方 | 効く条件 |
|---|---|---|---|
| ① GitHub | main への直接 push、承認無しのマージ、force push、削除 | `bin/setup.sh protect`（手元で 1 回） | **非公開リポジトリは有料プラン**（個人は Pro、組織は Team） |
| ② 手元 | main 以外のブランチ、未コミットの変更、push していないコミットを本番へ送る | 何もしなくて効く（`bin/deploy.sh` に組み込み） | 常に |
| ③ サーバー | 何が出るか見ずに出す、誰が出したか分からない | 何もしなくて効く | 常に（本番構成で動いているとき） |

### ① GitHub: PR と承認が無いと main に入らない

```bash
bin/setup.sh protect      # 担当者の GitHub ユーザー名と、承認の人数を聞く
```

ルールセット（main への PR 必須、CODEOWNERS の承認必須、承認後の push で承認を無効化、
未解決コメントがあるとマージ不可、force push と削除の禁止、**管理者も例外なし**）と
`.github/CODEOWNERS` を入れる。**担当者が自分で作った PR は自分では承認できない**ので、
一人で運用するなら承認の人数を 0 にする（PR は要るが承認は要らない）。

無料プランの非公開リポジトリでは API が 403 を返す。そのときは②③だけになり、
「main へ直接 push しない」は**運用で守る**（エンジニアには PR を出してもらい、
main へ push する権限を持つのは担当者だけ、と決める）。

### ② 手元: main の先頭と完全に同じものしか本番へ送れない

`bin/deploy.sh --remote=…` は、向こうが本番構成で動いていると、送る前にこれを確かめる:

- いまのブランチが `DEPLOY_BRANCH`（既定 `main`。`.env` で変えられる）
- コミットしていない変更が無い
- `origin/main` の先頭と**同じコミット**（push していないコミットが無く、古くもない）

1 つでも違えば**送らない**。エンジニアが自分のブランチや作業中のファイルを本番へ出す道が、
ここで閉じる。サーバーで `git pull` する構成でも、サーバーが main 以外にいれば止まる。

**向こうが本番かどうか判定できないとき（止まっている・初回）は本番として扱う。**
開発・検証サーバー（`compose.prod.yaml` 無しで動いているもの）にはこの検査は掛からず、
ブランチも未コミットの変更も送れる（今までどおり）。

### ③ サーバー: 何が出るかを見せ、プロジェクト名を打たせ、記録する

本番へ出す前に、出るコミットと注意の要るファイルを見せる:

```
[deploy] 出るもの（myshop、本番）:
  コード: 3f2a1c0 → 9b7e4d2（3 コミット）
    9b7e4d2 送料無料の閾値を 5,000 円に
    1c0d8a3 会員登録の確認メールの文面
    77ab019 fix: 商品一覧の並び順
  変わるファイル: 6 件
  ⚠ migration が含まれます。DB の構造が変わります。戻すには backups/ が要ります

  本番に出します。続けるなら、プロジェクト名 myshop を入力してください（それ以外で中止）:
  >
```

`y` ではなく**プロジェクト名を打つ**（`bin/reset.sh` の `CONFIRM_DESTROY` と同じ考え。
指が覚えて通してしまわないように）。打つ前なら何も変わっていない。
非対話（cron や CI）なら `CONFIRM_DEPLOY=<プロジェクト名>`。

**見るだけ**なら `--check`。検査と要約を出して、何も送らず何も変えない:

```bash
bin/deploy.sh --check --remote=shop:/srv/myshop
```

出したものはサーバーの `var/deploy.log` に残る（日時、sha、pull か push か、誰が、結果）:

```
2026-09-08T07:12:03Z  9b7e4d2…  push  taro@example.com@macbook  start
2026-09-08T07:15:41Z  9b7e4d2…  push  taro@example.com@macbook  done
```

### 緊急で main 以外を出す

GitHub が落ちている、レビューを待てない障害対応、など。**記録に残る**形でだけ通す:

```bash
DEPLOY_UNREVIEWED=<プロジェクト名> bin/deploy.sh --remote=shop:/srv/myshop
```

`var/deploy.log` に `UNREVIEWED` と残る。落ち着いたら、出したものを PR にして main へ入れる
（入れないと、次の deploy で main の中身に戻る）。

### 誰に何を渡すか

| 人 | 持つもの | 持たないもの |
|---|---|---|
| エンジニア | リポジトリへの push（ブランチ）、開発・検証サーバーの SSH | **本番の SSH**、main への push（①があれば） |
| 担当者 | main へのマージ（承認）、本番の SSH、`bin/deploy.sh` | |

**本番の SSH を持つ人は、②③を素通りしてファイルを置ける。** ②③は「持っている人が
うっかり出す」ことを止めるもので、「持っている人が故意に出す」ことは止められない。
だから本番の SSH はエンジニアに渡さない。

## PHP のパッチを受け取る

PHP と Debian のパッチはイメージの側に入る（EC-CUBE 本体のボリュームの外）。**受け取り方は
イメージの持ち方で違う。**

| `.env` の `ECCUBE_IMAGE` | パッチが入る契機 | やること |
|---|---|---|
| 追跡タグ（`…/ec-cube:4.3`） | 土台が変わった翌朝の焼き直し（月曜は全部。緊急時は当日） | `bin/deploy.sh` を打つ。毎回引き直し、イメージが新しければ作り直す |
| 日付タグ・`-vX.Y.Z` | 入らない（固定のため） | タグを新しいものへ書き換えて `bin/deploy.sh` |
| 無し（手元で build） | **作り直したときだけ** | `bin/deploy.sh --rebuild`（土台を引き直して build。数分） |

手元で build する環境は、放っておくと最初に build した日の PHP のまま残る。コードを出す
予定が無くても、週に 1 回は作り直す。サーバーの cron に置くなら:

```cron
# 毎週月曜 04:00（配布イメージの焼き直しの 1 時間後）。本番は CONFIRM_DEPLOY が要る
0 4 * * 1 cd /srv/myshop && CONFIRM_DEPLOY=myshop bin/deploy.sh --no-pull --rebuild >> var/rebuild.log 2>&1
```

**nginx / redis / DB などのミドルウェアも毎回引き直す**（`docker compose pull --ignore-buildable`）。`up -d` は
同じ名前のイメージが手元にあると取りに行かないので、`nginx:1.30-alpine` のような系列タグは引き直さない限り
最初の日の版のまま残る（docs/security-updates.md）。

**nginx と caddy の設定ファイルが変わっていれば、確かめてから再起動する**（1 秒ほど止まる）。`up -d` は、イメージも
compose も同じなら、bind mount した設定ファイル（`docker/nginx/default.conf`・`docker/caddy/Caddyfile`）が変わっても
作り直さない。nginx は起動のときにしか設定を読まないので、v1.0.18 までは deploy しても新しい設定が効かなかった。
前回に当てた設定の指紋は `var/deploy-conf/` にあり、無い初回も 1 回だけ再起動する。設定に誤りがあれば
（`nginx -t`・`caddy validate`）再起動せず、古い設定のまま動かしてメンテナンス表示で止まる。
**DB の設定（`docker/mariadb/conf.d`）は再起動しない**（接続が全部切れるため）。変わったことだけを言うので、
お客さんの少ない時間に `docker compose restart db`。

build（配布イメージなら pull）はメンテナンス表示より**前**に走るので、その数分は古いサイトのまま
動く。メンテナンス表示になるのはそのあとで、退避・コンテナの作り直し・migration・プラグインの DB の追いつき・proxy の生成・
キャッシュの組み立て・疎通確認が終わるまで続く（イメージが変わらなくても、これは毎回同じ）。
疎通確認に失敗すると**メンテナンス表示のまま止まる**（壊れた画面を出さないため）。そのときは
`bin/plugin.sh doctor` で原因を見て、直してからもう一度 `bin/deploy.sh` を打つ。

**プラグインをファイルだけ新しくしても（`git -C app/Plugin/<Code> pull` など）、deploy が DB を追いつかせる。**
`bin/plugin.sh sync` を migration のあとに打ち、版が変わったプラグインには本体の更新処理
（ストアから更新したのと同じ。スキーマ更新と `PluginManager::update()`）を、版は同じでも
エンティティが変わったものにはスキーマ更新だけを流す。これが無いと、列やテーブルを足した版で
画面が「Column not found」の 500 になり、疎通確認で止まってメンテナンス表示のまま残る。
変わっていないプラグインには何もしない（1 個 7 秒ほどかかるため）。

**列やテーブルが消える・名前が変わる更新は、打つ前に止まる。** プラグインの新しい版が列を使わなくなったときや、
4.2 / 4.3 で無効のプラグインの列が残っているとき（本体のスキーマ更新は、無効のプラグインの列をデータごと消す）に
当たる。メンテナンス表示のまま止まるので、プラグインを前の版に戻すか（無効のものは有効にするか）して、もう一度
`bin/deploy.sh` を打つ。消えてよいと確かめたときだけ `DEPLOY_ALLOW_DROP=<プロジェクト名> bin/deploy.sh …`。

## 公開方式

```bash
# .env で公開方式を選ぶ（COMPOSE_PROFILES）
bin/publish.sh   # compose.prod.yaml を重ねて起動（配布イメージなら pull、なければ build）
```

| プロファイル | 公開方式 | 開けるポート |
|---|---|---|
| `tunnel` | Cloudflare Tunnel（既定） | なし（outbound のみ） |
| `caddy` | Caddy 自動 HTTPS（Let's Encrypt） | 80 / 443 |
| （未設定） | host nginx / AWS ALB の背後 | なし（127.0.0.1 束縛） |

- **tunnel**: **`bin/setup.sh tunnel`**（トークンを貼る → 繋がるか試す → 通れば `.env` に書く。
  Cloudflare の画面でやることも表示する）。手でやるなら `.env` に `TUNNEL_TOKEN`、ダッシュボードで
  公開ホスト名 → `http://nginx:80`。
- **caddy**: `.env` に `SITE_DOMAIN` を設定し、A レコードをこのサーバーへ向ける。
- **背後配置**: `COMPOSE_PROFILES` を空にすると nginx は `127.0.0.1:8080` のみで待ち受ける。

## メール送信

**Mailpit は開発専用**（`compose.override.yaml` にしか無く、本番構成には居ない）。本番は
**`bin/setup.sh mail`** で設定する（サービスを選んで質問に答える → 1 通試しに送る → 届けば `.env` に書く）。
手で書くなら `.env` の `MAILER_DSN`:

```bash
MAILER_DSN=smtp://user:pass@smtp.example.com:587      # SendGrid / Amazon SES / さくら 等
```

- 未設定だと `null://null` で**注文メール・会員登録・パスワード再発行が黙って破棄**される。
  Mailpit 宛てのままだと本番には居ないホストへ送って失敗する。どちらも画面は正常に見える
- `bin/publish.sh` はこの 2 つを止める（`FORCE_PUBLISH=1` で無視できる）。`bin/plugin.sh doctor` も本番で警告する
- 送信元アドレスは管理画面 → 設定 → 店舗設定 → メール設定。送信ドメインの SPF / DKIM は
  メールサービス側の手順に従う（無いと迷惑メールに入る）

---

[← README へ戻る](../README.md)
