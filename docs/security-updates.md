# ミドルウェアの脆弱性と Docker の設定を毎日点検する

nginx・PHP・DB・Redis などに重大な脆弱性が出たとき、**その日のうちに「直す PR と影響の説明」が
できていて、あとは人がマージしてリリースするだけ**、という状態を作る仕組み。

## 全体の流れ

```
03:00 JST  build-image（毎日）   土台の PHP イメージが変わった組だけ焼き直す（月曜は全部）
04:00 JST  security-scan（毎日） 全イメージを Trivy で調べ、保守期限と Docker の設定も見る → 要対応なら Issue
04:30 JST  ec-cube-watch（毎日） EC-CUBE 公式の脆弱性リスト・セキュリティ勧告・開発者向けガイドが増えたら Issue
           ec-cube-watch（毎月 1 日）サイト運営者向けのガイドラインを人が見るよう Issue で知らせる
05:00 JST  upstream-watch（毎日） EC-CUBE の新しいパッチ・正式版・系列、新しい PHP → 焼き直し・PR・Issue
焼き終わり kit-e2e                 焼いたイメージで init〜upgrade〜doctor を 6 組通す。main で落ちたら Issue
PR のたび  config-check            compose / docker/ を変える PR が決まりを破っていたら落とす
05:00 JST  Dependabot（毎日）    版を固定して書いてあるイメージの版上げ PR
           人（必要なら Claude）  Issue と PR を読み、うちの構成で効くかを調べ、直す PR を作る
           人                    PR を見てマージ → 必要ならリリース
利用者     bin/deploy.sh          配布イメージもミドルウェアも引き直し、変わったものだけ作り直す
```

| 役割 | 担当 | どこ |
|---|---|---|
| 見つける | GitHub Actions | `.github/workflows/security-scan.yml`・`.github/scripts/security_report.py` |
| 設定を守る | GitHub Actions | `.github/workflows/config-check.yml`・`.github/scripts/config_check.py`（毎日の点検でも走る） |
| 版上げの PR | Dependabot | `.github/dependabot.yml` |
| 判断と説明 | 人。手元の Claude Code に Issue を渡してもよい | 下の「判断を Claude に頼むとき」 |
| PHP / Debian のパッチを焼く | GitHub Actions | `.github/workflows/build-image.yml` |
| 利用者のサーバーへ届ける | `bin/deploy.sh` | 「0. イメージ」 |
| マージ・リリース | **人** | CLAUDE.md の開発フロー |

## 何が自動で、何が人か

**自動で届くもの（PR もリリースも要らない）**

- **PHP / Debian のパッチ**: 公式の `php:<版>-fpm-bookworm` が作り直されると、翌朝の build-image が
  その組だけ焼き直し、追跡タグ（`4.3` など）が動く。利用者は `bin/deploy.sh` で受け取る。
- **系列タグのミドルウェア**（`nginx:1.30-alpine`・`redis:7-alpine`・`mariadb:10.11` など）:
  上流が作り直せば、利用者の `bin/deploy.sh` が引き直す。

**人が要るもの（リポジトリを書き換える）**

- 系列そのものの乗り換え（保守が終わった nginx 1.27 → 1.30、MariaDB 10.6 → 10.11 など）
- 版を固定して書いてあるもの（`caddy:2.11.4-alpine`・`cloudflared:2026.8.3`）
- 配布イメージの PHP の版の一覧（`.github/build-matrix.json` と `bin/lib/image.sh`。新しい PHP・系列は upstream-watch が Issue で知らせる）

これらは Dependabot か人（手元の Claude Code）が PR にし、人がマージしてリリースする。
リリースしたものは、利用者が `bin/self-update.sh` → `bin/deploy.sh` で受け取る。

## 点検の Issue（ラベル `security-scan`）

- 要対応があるあいだ **1 つだけ**開いていて、本文が毎日最新になる。**中身が変わった日だけ**コメントが付く
  （通知はその日だけ来る）。要対応が無くなると閉じる。
- 要対応にするもの: 保守が終わった版・60 日以内に終わる版・修正版のある CRITICAL / HIGH・点検できなかったイメージ。
- 配布イメージ（ec-cube）は OS のパッケージだけを見る。`vendor` は EC-CUBE 本体の lock で、こちらでは触らない。
- **リポジトリの Security タブ（Code scanning）は別口。** `build-image.yml` が焼くたびに Trivy の結果（OS と `vendor`）を
  送るので、`vendor/composer/installed.json` の警告（twig・symfony・composer など）が並ぶ。これも本体の lock なので、
  **理由を付けて「Won't fix」で閉じる**（2026-11-26 に 103 件を閉じた）。送るのは止めない。閉じたあとも新しい CVE だけは
  新しい警告として挙がるので、本体側の状態は見え続ける。本体の修正版が出れば upstream-watch が焼き直しと知らせを出し、
  店へは `upgrade.sh` で入る。`vendor` 以外（OS のパッケージなど）の警告は閉じずに、上の点検の Issue と同じに扱う。
- **あえて配っている保守終了の版**（例: PHP 8.1。4.2 / 4.3 の対応一覧にあるため）は
  `.github/security-accept.json` の `accept` に理由と見直し期限を書いて外す。期限を過ぎると、また挙がる。
- **上流のイメージがまだ直していない CVE は、`vuln` に番号を並べて受け入れられる。** イメージ（タグを除く）・
  パッケージ・CVE の番号で当て、理由と見直し期限（`review_by`。外に面したものは短く、30 日ほど）を必ず書く。
  期限を過ぎるか、**並べた番号に無い CVE が出たら、また挙がる**（同じパッケージをまるごと外さない）。
  受け入れたものは、Issue の本文の「受け入れ済み・開発用（参考）」に件数と理由が出る。
- **開発でだけ使うイメージ**（`compose.override.yaml` にだけ出てくる node・phpMyAdmin・mailpit）は、本番の構成では
  動かず 127.0.0.1 にしか開かないので、要対応にせず「参考」に件数だけ出す。

### 挙がったときの判断

| 状況 | すること |
|---|---|
| 系列タグのイメージで、上流がもう直している | 何もしない（利用者の `deploy.sh` が引き直す）。急ぐなら利用者へ案内 |
| 系列タグのイメージで、上流がまだ直していない | 最新のタグでも直っていないことを確かめ、うちでの効き方を読んで、`vuln` に理由と期限を付けて受け入れる。期限が来たらもう一度見る |
| 保守が終わった系列 | 乗り換える PR（設定の書き方が変わっていないか確かめる） |
| 配布イメージの OS パッケージ | 土台が変わっていなくても Debian 側だけ直ることがある。`build-image` を `refresh: true` で手動実行 |
| うちの構成では効かない（使っていないモジュールなど） | 理由を Issue にコメントして、受け入れるなら `security-accept.json` |

**影響の見積もりは、うちの設定を読んで決める。** 2026-11 の nginx（NGINX2Root）では、10 件のうち
同梱の構成で効くのは resolver の 1 件だけだった（HTTP/2・TLS は nginx で受けていない）。
一方、`lb.conf.example` を写して nginx で HTTPS を受けている利用者には、深刻な 2 件が効いた。

## Docker の設定の点検

compose はファイルではなく **`docker compose config` で展開した結果**を見る（上書きとアンカーを経た、実際に効く値）。
本番 3 通り（MariaDB / PostgreSQL / 外部 DB）・複数ホストのアプリ層・開発の 5 通りを展開する。

| 決まり | 中身 | 由来 |
|---|---|---|
| `cap-drop-all` / `no-new-privileges` | 全サービスに `<<: *hardened` | #112 |
| `cap-add` | 許可するのは CHOWN / DAC_OVERRIDE / FOWNER / SETUID / SETGID / KILL / NET_BIND_SERVICE / SYS_NICE だけ | #112 |
| `privileged` / `host-namespace` / `docker-sock` | どれも禁止（ホストの root と同じになる） | |
| `networks` / `backend-only` | ネットワークを明示する。DB / Redis / ec-cube / worker は公開層（frontend）に置かない | #117 |
| `port-bind` | 127.0.0.1 に束縛する。例外は本番の caddy（80/443）と、複数ホストの nginx（LB から） | |
| `image-tag` | 本番で `latest` や版の無いイメージを使わない | |
| `secret-scope` | root パスワード・TUNNEL_TOKEN・BACKUP_* を持ち主以外に渡さない。公開層に秘密を渡さない | #107 |
| `required-secret` | DB_PASSWORD / DB_ROOT_PASSWORD / ECCUBE_AUTH_MAGIC は `:?` で必須（compose.yaml の文字を、コメントを除いて探す。展開後の値からは `:?` が分からないため） | #110 |
| `nginx-*` / `caddy-*` | Server の版を出さない・ドットファイルを 403・nosniff / X-Frame-Options / Referrer-Policy | |
| `trivy:*` | Dockerfile の設定スキャン（CRITICAL / HIGH） | |

開発の道具（mailpit / node / phpmyadmin）は固めが無くても警告どまり（127.0.0.1 にしか開かないことは見る）。
**決まりの例外は `.github/security-accept.json` の `config` に、理由を付けて書く**（いまは Dockerfile が root で
終わること。entrypoint が uid を揃えてから www-data に落とすため）。

## 判断を Claude に頼むとき

**自動では動かしていない**（2026-11-19 に決めた）。GitHub Actions で動かすと API の従量課金が要るので採らなかった。
claude.ai の定期ルーティン（`/schedule`）は作ってあるが、止めてある。点検の Issue が立ったら、手元の Claude Code に
「security-scan の Issue を見て」と頼めば、下と同じことをする。定期で回したくなったら、ルーティンを
有効にするだけでよい（**コネクタは付けない**。外の人が書いた文章を毎日読むので、メールや会計に手が届かないように）。

**頼むときの指示（要約。ルーティンにもこれが入っている）**

1. ラベル `security-scan` の開いた Issue と、Dependabot の開いた PR を読む
2. 項目ごとに、上の表のどれに当たるかを決める（設定の違反なら、決まりを直すのか例外にするのか）。そのとき `compose*.yaml`・`docker/nginx/*.conf`・
   `docker/caddy/Caddyfile`・`docker/php/*` を読み、**うちの構成で本当に効くか**を書く
3. リポジトリを書き換える必要があるものは、作業ブランチを切って PR を作る。本文には
   影響の表・確かめたこと／確かめていないこと（分けて書く）・リリースノートの下書き
4. Issue に「今日の判断」をコメントする（前日と同じなら書かない）
5. **マージしない・main へ push しない・リリースしない・タグを打たない**

**クラウドで動かすときにできないこと**: クラウドの環境で Docker が動くとは限らないので、画面が出るかまでは
確かめられない。PR の「確かめていないこと」に書かせ、人がマージ前に手元で見る。

## EC-CUBE 公式の情報（ec-cube-watch.yml）

Trivy が見るのはイメージの中のパッケージで、**EC-CUBE 本体の脆弱性は見ない**（vendor は本体の lock）。本体の分は
公式の発表を見張る。毎日、次の 3 つを読み、前回から増えたものがあればラベル `ec-cube-watch` の Issue を開く。

| 見る先 | 何が分かるか |
|---|---|
| [脆弱性リスト](https://www.ec-cube.net/info/weakness/) | 本体の脆弱性と、対象の版・深刻度 |
| [EC-CUBE/ec-cube のセキュリティ勧告](https://github.com/EC-CUBE/ec-cube/security/advisories) | 同じもの（GitHub 側。CVE が付く） |
| 開発者向けのセキュリティガイドライン（EC-CUBE/doc4.ec-cube.net の `_pages/security-guideline/`） | カスタマイズとプラグインを作るときの決まり |

- 前回の状態は、そのラベルのいちばん新しい Issue の本文に隠して持つ。**そのラベルの Issue を消すと、次の回が「初回」に
  なる**（いまある全部を記録し直すだけで、知らせは出ない）
- 読めなかった元は前回の状態を引き継ぎ（「消えた」と扱わない）、ラベル `ec-cube-watch-error` の Issue を 1 つだけ開く
- 増えた Issue を閉じるのは人。中身を読み、配っている系列（4.2・4.3・4.4）に関係するか、修正版が出たら `bin/upgrade.sh` の
  案内をリリースノートに書くか、`docs/security.md` を直すかを決めてから閉じる。手元の Claude Code に Issue を渡してよい

**サイト運営者向けの「[セキュリティ対策ガイドライン](https://www.ec-cube.net/security/guideline/)」は機械では読めない**
（ブラウザの確認がかかっている。すり抜けない）。毎月 1 日に、ラベル `ec-cube-guideline` の Issue で「開いて見る」よう知らせる。
変わっていたら、ページのスクリーンショットか本文を手元の Claude Code に渡して `docs/security.md` に反映する。

## 上流の新しい版（upstream-watch.yml）

EC-CUBE と PHP の新しい版に、キットを追いつかせる。毎日、`.github/build-matrix.json`（焼く組の一覧）と上流
（Packagist・EC-CUBE/ec-cube のブランチと各系列の `composer.json`・README の対応一覧・CI の matrix・endoflife.date の PHP・
PECL の phpredis）を比べる。

| 出たもの | 自動でやること | 人がやること |
|---|---|---|
| 配っている系列のパッチ版（4.3.2） | その系列を当日焼き直す（build-image の refresh）。焼き終わりで kit-e2e が流れる | 上流のリリースノートを読み、セキュリティの修正なら利用者に知らせる |
| 開発版で配っている系列の正式版（4.4.0） | 一覧を `~4.4.0` に変える PR を作り、そのブランチに kit-e2e と config-check を流す | PR に文書とサイトの直しを足してマージ。次のリリースで案内 |
| プレリリース（4.4.0-RC1） | 知らせるだけ | なし |
| 新しい系列（4.5） | Issue に手順を並べる | 移植（PHP・phpredis・一覧・`image.sh`・プラグイン全数・文書） |
| 系列が許す PHP の変化・新しい PHP（8.6） | Issue で知らせる | 配るかを決める。**既定の PHP は動かさない**（短いタグの店の PHP が変わる） |
| 上流が README か CI のどちらかに載せた PHP（キットがその系列で配る最新より新しいもの） | Issue で知らせる（どちらに載ったかも書く。もう片方に後から載っても、二度は言わない） | 同上。phpredis が組めるかと、公式の `php:<版>-fpm-bookworm` で Dockerfile が通るかを手元で焼いて確かめる |
| phpredis の正式版（キットが使っているより新しいもの） | Issue で知らせる | 配っている PHP の全部で組めるかを確かめ、上げるなら一覧と `image_phpredis_for_series` を揃える |

**店の EC-CUBE と PHP は勝手に上がらない。** 焼き直したイメージに新しいパッチが入っても、店の本体（`eccube_app`
ボリューム）は店の人が `bin/upgrade.sh` を打つまでそのまま。PHP のマイナー版が変わるイメージは、deploy / publish が
引いたところで止める（`image_php_drift_guard`）。系列をまたぐ upgrade は点検と `--rehearsed` が要る。

**composer.json の制約だけでは、上流が新しい PHP に対応した日が分からない。** 4.4 は `^8.2` で、8.6 が出た日から許している。
上流が実際に対応したと分かるのは README の対応一覧と CI に載った日なので、そちらも見る。PHP 8.6 は出た日（2026-11）の
時点で上流の README・CI に無く、phpredis 6.3.0 は 8.6 で組めず（6.4.0RC1 なら組める）、公式の `php:8.6-fpm` は pecl を持たず
fpm が ZTS だった（Dockerfile の `pecl install redis` がそのまま落ちる）。

- 前回の状態は、ラベル `upstream-watch` のいちばん新しい Issue の本文に隠して持つ。読めなかった元は引き継ぎ、
  ラベル `upstream-watch-error` の Issue を 1 つだけ開く
- **正式版の PR を作るには、Settings → Actions → General の「Allow GitHub Actions to create and approve pull requests」を
  オンにする。** オフだとブランチ（`auto/eccube-<系列>-stable`）だけ push して、Issue に「PR を作って」と書く
- 一覧をワークフローの外（`.github/build-matrix.json`）に置いているのは、GITHUB_TOKEN が `.github/workflows/` を push できないため

**kit-e2e が main で落ちたら**、ラベル `kit-e2e` の Issue が開く。焼き終わりで落ちたなら、配っているイメージで店の操作が
通らないということなので、まず追跡タグを前のリリースへ戻す（build-image の `restore_floating_from`）。

## 利用者の側

- **追跡タグ（`ECCUBE_IMAGE=…/ec-cube:4.3`）にして `bin/deploy.sh` を回していれば**、上流のイメージ
  （公式の `php:*-fpm-bookworm`・nginx・redis など）に入ったパッチは、翌日に入る。
  **Debian のパッケージだけが直って、公式の PHP イメージがまだ作り直されていないときは、翌日には入らない。**
  月曜の全部の焼き直しを待つか、急ぐなら `build-image` を `refresh: true` で手動実行する。
- `bin/deploy.sh` はミドルウェアも引き直す（`docker compose pull --ignore-buildable`）。以前は ec-cube だけで、
  nginx などは最初に引いた日の版のまま残っていた。
- 手元で build している環境は `bin/deploy.sh --rebuild`（docs/deploy.md「PHP のパッチを受け取る」）。
