#!/usr/bin/env bash
# キットを最初から最後まで通して試す（kit-e2e.yml が系列 × DB の組で流す）。
#
#   .github/scripts/kit-e2e.sh <系列 4.2|4.3|4.4> <mysql|postgresql>
#
# 流れ: init → ページが開く → security.sh check → backup → DB を変えて restore（戻ったか）→
#       同じ系列で upgrade（作り直し・migration・ページの確認・切り戻しの仕組みを通る。買い換えたプラグインへの引き継ぎも）→
#       ページが開く → doctor →
#       会員・注文・画像を置いて本番構成で起動 → deploy（データが残るか。列が消える更新は止まるか）→ reset.sh が止まる
#
# **使い捨ての場所でだけ動かす。** .env を作り直すので、.env がすでにある場所では動かない（店の .env を消さないため）。
# 手元で試すなら git worktree を作って、その中で打つ。CI（GITHUB_ACTIONS=true）はまっさらな checkout なので気にしない。
set -euo pipefail
series="${1:?系列（4.2 / 4.3 / 4.4）}"
engine="${2:?mysql か postgresql}"
cd "$(dirname "$0")/../.."
image="ghcr.io/${E2E_IMAGE_REPO:-kurozumi/eccube-kit}/ec-cube:${series}"
proj="kite2e$(printf '%s' "$series" | tr -d .)${engine:0:2}"

step() { echo; echo "::group::$*" 2>/dev/null || true; echo "===== $*"; }
endstep() { echo "::endgroup::" 2>/dev/null || true; }
fail() { echo "::error::$*"; echo "[e2e] 失敗: $*" >&2; exit 1; }

if [ -e .env ] && [ "${GITHUB_ACTIONS:-}" != true ]; then
    fail ".env があります。店の .env を消さないよう、使い捨ての worktree の中で打ってください"
fi

# ---------------------------------------------------------------- 準備
step "一覧と bin/lib/image.sh が揃っているか（${series}）"
# 焼く組は .github/build-matrix.json、スクリプトが選ぶ PHP と phpredis は bin/lib/image.sh。ずれると、
# 焼いていないタグ（4.4-php8.6）を引きにいく・違う phpredis で焼く、が黙って起きる。upstream-watch の PR は一覧しか変えない
# shellcheck source=../../bin/lib/image.sh
. bin/lib/image.sh
python3 - "$series" "$(image_php_versions_for_series "$series")" "$(image_php_for_series "$series")" "$(image_phpredis_for_series "$series")" <<'PY2'
import json, sys
s, phps, default, redis = sys.argv[1], sys.argv[2].split(), sys.argv[3], sys.argv[4]
rows = [r for r in json.load(open('.github/build-matrix.json', encoding='utf-8')) if r['series'] == s]
bad = []
if sorted(r['php'] for r in rows) != sorted(phps):
    bad.append(f"PHP: 一覧 {sorted(r['php'] for r in rows)} / image.sh {sorted(phps)}")
d = [r['php'] for r in rows if r['default']]
if d != [default]:
    bad.append(f"既定の PHP: 一覧 {d} / image.sh {default}")
if {r['phpredis'] for r in rows} != {redis}:
    bad.append(f"phpredis: 一覧 {sorted({r['phpredis'] for r in rows})} / image.sh {redis}")
if len({r['eccube'] for r in rows}) != 1:
    bad.append(f"制約が組ごとに違う: {sorted({r['eccube'] for r in rows})}")
for b in bad:
    print(f"::error::{s}: {b}")
sys.exit(1 if bad else 0)
PY2
endstep

step "準備（${series} / ${engine}）"
python3 - "$engine" "$proj" <<'PY'
import re, sys
engine, proj = sys.argv[1], sys.argv[2]
s = open('.env.example', encoding='utf-8').read()
s = re.sub(r'(?m)^DB_ENGINE=.*$', f'DB_ENGINE={engine}', s)
s = re.sub(r'(?m)^COMPOSE_PROFILES=.*$', 'COMPOSE_PROFILES=', s)   # 公開層（tunnel / caddy）は立てない
s += f'\nCOMPOSE_PROJECT_NAME={proj}\n'
open('.env', 'w', encoding='utf-8').write(s)
PY
endstep

# shellcheck source=../../bin/lib/compose.sh
. bin/lib/compose.sh

# ページ: トップと商品一覧は 200、ほかは 500 番台と無応答でないこと（upgrade.sh の確かめ方と同じ）
pages() {
    local base admin code p bad=""
    base="$(compose_nginx_url)"
    admin="$(grep -E '^ECCUBE_ADMIN_ROUTE=' .env | tail -1 | cut -d= -f2-)"
    for p in / /products/list; do
        code="$(curl -s -o /dev/null -w '%{http_code}' -H 'X-Forwarded-Proto: https' "${base}${p}")" || code=000
        echo "  ${p} ${code}"
        [ "$code" = 200 ] || bad="${bad} ${p}(${code})"
    done
    for p in /cart /entry /contact /mypage/login /help/about "/${admin:-admin}/login"; do
        code="$(curl -s -o /dev/null -w '%{http_code}' -H 'X-Forwarded-Proto: https' "${base}${p}")" || code=000
        echo "  ${p} ${code}"
        case "$code" in 000|5*) bad="${bad} ${p}(${code})" ;; esac
    done
    # /_fragment（Symfony の fragments の入口）は nginx で塞いでいる。開いていれば 4.0〜4.3 で危ない
    for p in /_fragment /index.php/_fragment; do
        code="$(curl -s -o /dev/null -w '%{http_code}' -H 'X-Forwarded-Proto: https' "${base}${p}")" || code=000
        echo "  ${p} ${code}"
        [ "$code" = 404 ] || bad="${bad} ${p}(${code}。404 のはず)"
    done
    [ -z "$bad" ] || fail "開かないページ:${bad}"
}

# DB に SQL を 1 行流して、結果を出す
sql() {
    if [ "$engine" = postgresql ]; then
        docker compose exec -T db sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -c "$0"' "$1"
    else
        docker compose exec -T db sh -c 'MYSQL_PWD="$MYSQL_PASSWORD" mysql -h 127.0.0.1 -u "$MYSQL_USER" -D "$MYSQL_DATABASE" -N -e "$0"' "$1"
    fi
}

# ---------------------------------------------------------------- init
step "init（${image}）"
bin/init.sh --image="$image"
endstep

step "ページ（init のあと）"
pages
endstep

step "security.sh check"
rc=0; bin/security.sh check || rc=$?
# 0 = 要確認なし、2 = 要確認あり（まっさらな店は管理者の 2 段階認証が OFF なので 2 になる）。1 = 見られなかった
[ "$rc" = 0 ] || [ "$rc" = 2 ] || fail "security.sh check が見られないものを出した（${rc}）"
endstep

# ---------------------------------------------------------------- backup → restore
step "backup"
bin/backup.sh
# 毎日の世代と同じ名前（日時だけ）。init や restore の「変える前の控え」（-before-）は除く
dir=""
for d in backups/2*; do case "$d" in *-before-*) ;; *) [ -d "$d" ] && dir="$d" ;; esac; done
[ -n "$dir" ] && [ -f "$dir/db.sql.gz" ] || fail "バックアップができていない（${dir:-無し}）"
echo "  ${dir}"
endstep

step "restore（DB を変えてから戻す）"
before="$(sql "SELECT shop_name FROM dtb_base_info WHERE id = 1" | tr -d '\r')"
sql "UPDATE dtb_base_info SET shop_name = 'E2E_CHANGED' WHERE id = 1" >/dev/null
[ "$(sql "SELECT shop_name FROM dtb_base_info WHERE id = 1" | tr -d '\r')" = E2E_CHANGED ] || fail "DB を変えられなかった"
CONFIRM_RESTORE="$proj" bin/restore.sh "$dir"
after="$(sql "SELECT shop_name FROM dtb_base_info WHERE id = 1" | tr -d '\r')"
echo "  shop_name: ${before} → E2E_CHANGED → ${after}"
[ "$after" = "$before" ] || fail "restore で DB が戻っていない（${after}）"
pages
endstep

# ---------------------------------------------------------------- upgrade（同じ系列）
# 上げる先は .github/build-matrix.json の制約（正式版が無い系列は 4.4.x-dev、あれば ~4.4.0）。
# ここに系列ごとの版を書かない: 正式版が出て matrix を変える PR（upstream-watch）が、ここまで直さずに済むように
# （pipefail の下でパイプの読み手を先に終わらせない。変数に取ってから切る）
m="$(grep -o "\"series\":\"${series}\",\"eccube\":\"[^\"]*\"" .github/build-matrix.json || true)"
to="${m%%$'\n'*}"; to="${to##*\"eccube\":\"}"; to="${to%\"}"
[ -n "$to" ] || fail ".github/build-matrix.json に ${series} がありません"
# 買い換えたプラグイン（--replace）。古いほう（KitOld）が持つ表と、会員に足した列のデータを、新しいほう（KitNew）が引き継ぐか。
# <コード> <版> <会員に足す列>
paid_plugin() {
    local code="$1" ver="$2" col="$3" d="$4/$1"
    mkdir -p "$d/Entity"
    printf '{"name": "ec-cube/%s", "version": "%s", "description": "kit-e2e", "type": "eccube-plugin", "extra": {"code": "%s"}}\n' "$(printf '%s' "$code" | tr 'A-Z' 'a-z')" "$ver" "$code" > "$d/composer.json"
    cat > "$d/Entity/CustomerTrait.php" <<PHP
<?php

namespace Plugin\\${code}\\Entity;

use Doctrine\\ORM\\Mapping as ORM;
use Eccube\\Annotation\\EntityExtension;

/**
 * @EntityExtension("Eccube\\Entity\\Customer")
 */
#[\\Eccube\\Attribute\\EntityExtension(\\Eccube\\Entity\\Customer::class)]
trait CustomerTrait
{
    /** @ORM\\Column(name="${col}", type="string", length=255, nullable=true) */
    #[ORM\\Column(name: '${col}', type: 'string', length: 255, nullable: true)]
    private \$${col};
}
PHP
    cat > "$d/Entity/KitMemo.php" <<PHP
<?php

namespace Plugin\\${code}\\Entity;

use Doctrine\\ORM\\Mapping as ORM;

/**
 * @ORM\\Table(name="plg_kit_memo")
 * @ORM\\Entity
 */
#[ORM\\Table(name: 'plg_kit_memo')]
#[ORM\\Entity]
class KitMemo
{
    /**
     * @ORM\\Id
     * @ORM\\Column(name="id", type="integer")
     */
    #[ORM\\Id]
    #[ORM\\Column(name: 'id', type: 'integer')]
    private \$id;

    /** @ORM\\Column(name="memo", type="string", length=255) */
    #[ORM\\Column(name: 'memo', type: 'string', length: 255)]
    private \$memo;
}
PHP
}
step "買い換えたプラグインの準備（KitOld のデータを置く）"
paid_plugin KitOld 1.0.0 kit_paid_rank app/Plugin
bin/plugin.sh install KitOld
sql "INSERT INTO plg_kit_memo (id, memo) VALUES (7, 'HIKITSUGU')" >/dev/null
sql "INSERT INTO dtb_customer (id, name01, name02, email, password, secret_key, create_date, update_date, discriminator_type, kit_paid_rank) VALUES (900002, 'E2E', 'KAIKAE', 'e2e2@example.com', 'x', 'kit-e2e-key2', '2026-01-01 00:00:00', '2026-01-01 00:00:00', 'customer', 'GOLD')" >/dev/null
# 本体の表に残るコード。片方は、わざと新しいほうに無いクラスを指す（あとで直す）
sql "INSERT INTO dtb_csv (id, csv_type_id, entity_name, field_name, disp_name, sort_no, enabled, create_date, update_date, discriminator_type) SELECT 900001, MIN(csv_type_id), CONCAT('Plugin', CHR(92), 'KitOld', CHR(92), 'Entity', CHR(92), 'Nai'), 'memo', 'memo', 999, '1', '2026-01-01 00:00:00', '2026-01-01 00:00:00', 'csv' FROM dtb_csv" >/dev/null
# プラグインが app/template に写したテンプレート。中に古いコードが書いてある
twig=app/template/default/Block/kit_memo.twig
mkdir -p "$(dirname "$twig")"
printf "{%% set m = repository('Plugin\\\\\\\\KitOld\\\\\\\\Entity\\\\\\\\KitMemo') %%}{%% include 'KitOld/a.twig' %%}{# NotKitOld/ #}\\n" > "$twig"
twig_was="$(cat "$twig")"
# 店が足したページ（プラグインの側には無い）と、中に古いコードが書かれていない写し（手を入れていないので、新しいほうのものに替わる）
mkdir -p app/template/default/KitOld app/Plugin/KitOld/Resource/template/Block
echo 'MISE NO PAGE' > app/template/default/KitOld/mise.twig
echo 'FURUI' | tee app/Plugin/KitOld/Resource/template/Block/kit_plain.twig > app/template/default/Block/kit_plain.twig
sql "INSERT INTO dtb_page (id, page_name, url, file_name, edit_type, create_date, update_date, discriminator_type) VALUES (900001, 'E2E', 'kit_e2e_page', 'KitOld/mise', 2, '2026-01-01 00:00:00', '2026-01-01 00:00:00', 'page')" >/dev/null
# @ 付きは app/template/<テーマ>/ を読まない。テーマにしか無いものを指していたら、引き継げないと言って止まる（あとで直す）
sql "INSERT INTO dtb_page (id, page_name, url, file_name, edit_type, create_date, update_date, discriminator_type) VALUES (900002, 'E2E', 'kit_e2e_page2', '@KitOld/mise', 2, '2026-01-01 00:00:00', '2026-01-01 00:00:00', 'page')" >/dev/null
paid_data() { sql "SELECT (SELECT memo FROM plg_kit_memo WHERE id = 7), (SELECT kit_paid_rank FROM dtb_customer WHERE id = 900002)" | tr -d '\r' | tr '|' '\t'; }
want="$(printf 'HIKITSUGU\tGOLD')"
[ "$(paid_data)" = "$want" ] || fail "買い換え前のデータを置けていない"
endstep

step "upgrade --replace（列が違う → 店に触る前に止まる）"
paid_plugin KitNew 2.0.0 kit_other var/plugin-new
rc=0; { yes y || true; } | bin/upgrade.sh "$to" --replace=KitOld:KitNew > replace.log 2>&1 || rc=$?
cat replace.log
[ "$rc" != 0 ] && grep -q 'kit_paid_rank' replace.log && grep -q '何も変えていません' replace.log || fail "列が違う買い換えが、始める前に止まらなかった"
[ -d app/Plugin/KitOld ] && [ ! -e app/Plugin/KitNew ] || fail "止まったのにフォルダが入れ替わっている"
pages
endstep

step "upgrade --replace（引き継ぐ先のクラスが無い → フォルダも DB も元に戻る）"
paid_plugin KitNew 2.0.0 kit_paid_rank var/plugin-new
mkdir -p var/plugin-new/KitNew/Resource/template/Block
echo 'ATARASHII' > var/plugin-new/KitNew/Resource/template/Block/kit_plain.twig
rc=0; { yes y || true; } | bin/upgrade.sh "$to" --replace=KitOld:KitNew > replace.log 2>&1 || rc=$?
cat replace.log
[ "$rc" != 0 ] && grep -q 'Nai: 引き継ぐ先が KitNew にありません' replace.log && grep -q '@KitOld/mise: 引き継ぐ先が KitNew にありません' replace.log && ! grep -q ' KitOld/mise: 引き継ぐ先' replace.log || fail "引き継ぐ先が無いのに止まらなかった"
rm -f replace.log
[ -d app/Plugin/KitOld ] && [ ! -e app/Plugin/KitNew ] && [ -d var/plugin-new/KitNew ] || fail "フォルダが元に戻っていない"
[ "$(sql "SELECT code FROM dtb_plugin WHERE code LIKE 'Kit%'" | tr -d '\r')" = KitOld ] || fail "DB のコードが元に戻っていない"
[ "$(paid_data)" = "$want" ] || fail "戻したあとにデータが無い"
[ "$(cat "$twig")" = "$twig_was" ] && [ "$(cat app/template/default/Block/kit_plain.twig)" = FURUI ] && [ ! -e app/template/default/KitNew ] || fail "app/template が元に戻っていない"
pages
sql "UPDATE dtb_csv SET entity_name = REPLACE(entity_name, 'Nai', 'KitMemo') WHERE id = 900001" >/dev/null
sql "UPDATE dtb_page SET file_name = '@KitOld/Block/kit_plain' WHERE id = 900002" >/dev/null
endstep

step "upgrade ${to}（同じ系列。本体の作り直し・migration・ページの確認）"
# yes は upgrade.sh が終わると SIGPIPE で落ちる。pipefail がそれを失敗にしないよう、yes の側の失敗は握る
{ yes y || true; } | bin/upgrade.sh "$to" --replace=KitOld:KitNew
bin/plugin.sh sync
[ "$(paid_data)" = "$want" ] || fail "買い換えたプラグインへ、データが引き継がれていない"
[ "$(sql "SELECT code FROM dtb_plugin WHERE code LIKE 'Kit%'" | tr -d '\r')" = KitNew ] || fail "DB のコードが新しくなっていない"
[ "$(sql "SELECT version FROM dtb_plugin WHERE code = 'KitNew'" | tr -d '\r')" = 2.0.0 ] || fail "新しいプラグインの更新処理が流れていない"
sql "SELECT entity_name FROM dtb_csv WHERE id = 900001" | grep -q KitNew || fail "CSV の設定が古いコードのまま"
[ "$(cat app/template/default/Block/kit_plain.twig)" = ATARASHII ] || fail "手を入れていない写しが、新しいプラグインのものに替わっていない"
[ "$(cat app/template/default/KitNew/mise.twig)" = 'MISE NO PAGE' ] || fail "店が足したページのテンプレートが運ばれていない"
[ "$(sql "SELECT file_name FROM dtb_page WHERE id = 900001" | tr -d '\r')" = KitNew/mise ] || fail "ページの行が古いコードのまま"
[ "$(sql "SELECT file_name FROM dtb_page WHERE id = 900002" | tr -d '\r')" = @KitNew/Block/kit_plain ] || fail "ページの行（@ 付き）が古いコードのまま"
cat "$twig"
grep -qF 'Plugin\\KitNew\\Entity' "$twig" && grep -qF "'KitNew/a.twig'" "$twig" && grep -qF 'NotKitOld/' "$twig" || fail "app/template に古いコードが残っている（か、関係ない所まで書き換えた）"
[ -d app/Plugin/KitNew ] && [ ! -e app/Plugin/KitOld ] || fail "フォルダが入れ替わっていない"
endstep

step "ページ（upgrade のあと）"
pages
endstep

step "plugin.sh list / doctor"
out="$(bin/plugin.sh list)"; echo "$out"
grep -qE '^\| KitNew +\| +1 \|' <<< "$out" || fail "list に導入状況が出ない"
sql "UPDATE dtb_plugin SET enabled = FALSE WHERE code = 'KitNew'" >/dev/null
out="$(bin/plugin.sh doctor 2>&1 || true)"
sql "UPDATE dtb_plugin SET enabled = TRUE WHERE code = 'KitNew'" >/dev/null
grep -A3 'インストール済みだが無効' <<< "$out" | grep KitNew || { echo "$out"; fail "doctor が無効なプラグインを挙げない"; }
bin/plugin.sh doctor
endstep

# ---------------------------------------------------------------- 本番構成で deploy（店のデータが残るか）
# 会員・注文・商品画像・独自の CSS を置いて本番構成で動かし、deploy を通すたびに 1 つも変わっていないことを見る。
# プラグイン（KitE2e）は会員の表に列を足すもの。版を上げて、列が増える・消えるの両方を試す。
plugin_version() { # plugin_version <版> <足す列…>
    local ver="$1" d=app/Plugin/KitE2e c
    shift
    mkdir -p "$d/Entity"
    printf '{"name": "ec-cube/kite2e", "version": "%s", "description": "kit-e2e", "type": "eccube-plugin", "extra": {"code": "KitE2e"}}\n' "$ver" > "$d/composer.json"
    # 4.2 / 4.3 はアノテーション、4.4 は属性で読む。両方書いておく
    {
        cat <<'PHP'
<?php

namespace Plugin\KitE2e\Entity;

use Doctrine\ORM\Mapping as ORM;
use Eccube\Annotation\EntityExtension;

/**
 * @EntityExtension("Eccube\Entity\Customer")
 */
#[\Eccube\Attribute\EntityExtension(\Eccube\Entity\Customer::class)]
trait CustomerTrait
{
PHP
        for c in "$@"; do
            printf '    /** @ORM\\Column(name="%s", type="string", length=255, nullable=true) */\n' "$c"
            printf "    #[ORM\\\\Column(name: '%s', type: 'string', length: 255, nullable: true)]\n" "$c"
            printf '    private $%s;\n\n' "$c"
        done
        echo '}'
    } > "$d/Entity/CustomerTrait.php"
}
image_path=/var/www/html/html/upload/save_image/kit-e2e.png
shop_data() { # 店のデータの写し（反映の前後で比べる）
    sql "SELECT id, name01, email, kit_e2e_memo FROM dtb_customer ORDER BY id" || return 1
    sql "SELECT id, name01, customer_id, payment_total FROM dtb_order ORDER BY id" || return 1
    sql "SELECT id, name FROM dtb_product ORDER BY id" || return 1
    sql "SELECT id, login_id, password FROM dtb_member ORDER BY id" || return 1
    docker compose exec -T ec-cube sha256sum "$image_path" || return 1
    cksum html/user_data/kit-e2e.css
}
same_data() { # same_data <いつ>
    local now
    now="$(shop_data)" || fail "$1: 店のデータを読めない"
    if [ "$now" != "$data" ]; then
        diff <(printf '%s\n' "$data") <(printf '%s\n' "$now") || true
        fail "$1: 店のデータが変わった・消えた"
    fi
    echo "  店のデータはそのまま（$1）"
}
has_column() { [ "$(sql "SELECT COUNT(*) FROM information_schema.columns WHERE table_name = 'dtb_customer' AND column_name = '$1'" | tr -d '\r')" != 0 ]; }

step "店のデータを置いて、本番構成で起動"
plugin_version 1.0.0 kit_e2e_memo
bin/plugin.sh install KitE2e
now="'2026-01-01 00:00:00'"
sql "INSERT INTO dtb_customer (id, name01, name02, email, password, secret_key, create_date, update_date, discriminator_type, kit_e2e_memo) VALUES (900001, 'E2E', 'KAIIN', 'e2e@example.com', 'x', 'kit-e2e-key', ${now}, ${now}, 'customer', 'KESANAIDE')" >/dev/null
sql "INSERT INTO dtb_order (id, customer_id, name01, name02, payment_total, create_date, update_date, discriminator_type) VALUES (900001, 900001, 'E2E', 'CHUMON', 12345, ${now}, ${now}, 'order')" >/dev/null
docker compose exec -T ec-cube sh -c "mkdir -p \"\$(dirname ${image_path})\" && printf 'kit-e2e-image' > ${image_path} && chown www-data:www-data ${image_path}"
echo '/* kit-e2e */' > html/user_data/kit-e2e.css
data="$(shop_data)" || fail "店のデータを読めない"
case "$data" in *KESANAIDE*12345*) ;; *) fail "会員か注文を置けていない" ;; esac
# 本番はメールの送り先が要る（publish.sh が確かめる）。送らないので、どこにも届かない宛先にする
{ grep -v '^MAILER_DSN=' .env; echo 'MAILER_DSN=smtp://127.0.0.1:1'; } > .env.e2e
cat .env.e2e > .env; rm -f .env.e2e
bin/publish.sh
# shellcheck source=../../bin/lib/guard.sh
. bin/lib/guard.sh
guard_is_prod_stack || fail "本番構成で動いていない"
for _ in $(seq 60); do
    [ "$(docker inspect --format '{{.State.Health.Status}}' "$(docker compose ps -q ec-cube)" 2>/dev/null)" = healthy ] && break
    sleep 3
done
pages
same_data "publish のあと"
endstep

step "本番の deploy は、確認が無ければ何もしない"
if bin/deploy.sh --no-pull </dev/null; then fail "確認なしで本番に出た"; fi
endstep

step "deploy（プラグインの列が増える）"
plugin_version 1.0.1 kit_e2e_memo kit_e2e_extra
CONFIRM_DEPLOY="$proj" bin/deploy.sh --no-pull
has_column kit_e2e_extra || fail "増えた列が DB に無い"
pages
same_data "deploy のあと"
endstep

step "deploy（プラグインの列が消える → 打つ前に止まる）"
plugin_version 1.0.2 kit_e2e_extra
rc=0; CONFIRM_DEPLOY="$proj" bin/deploy.sh --no-pull > deploy-drop.log 2>&1 || rc=$?
cat deploy-drop.log
[ "$rc" != 0 ] || fail "列が消える反映が止まらなかった"
# 例外の文は端末の幅で折り返されるので、列の名前と案内の両方で見る
grep -q 'kit_e2e_memo' deploy-drop.log && grep -q 'DEPLOY_ALLOW_DROP' deploy-drop.log || fail "止まった理由が、列が消えることではない"
rm -f deploy-drop.log
same_data "止まったあと"
code="$(curl -s -o /dev/null -w '%{http_code}' -H 'X-Forwarded-Proto: https' "$(compose_nginx_url)/")" || code=000
[ "$code" = 503 ] || fail "止まったのにメンテナンス表示になっていない（${code}）"
endstep

step "deploy（前の版に戻す → 開く）"
plugin_version 1.0.1 kit_e2e_memo kit_e2e_extra
CONFIRM_DEPLOY="$proj" bin/deploy.sh --no-pull
pages
same_data "前の版に戻したあと"
endstep

step "deploy（消えてよいと確かめたときだけ通る）"
plugin_version 1.0.2 kit_e2e_extra
if CONFIRM_DEPLOY="$proj" DEPLOY_ALLOW_DROP=chigau bin/deploy.sh --no-pull; then fail "違う名前の DEPLOY_ALLOW_DROP で通った"; fi
same_data "違う名前で断られたあと"
CONFIRM_DEPLOY="$proj" DEPLOY_ALLOW_DROP="$proj" bin/deploy.sh --no-pull
if has_column kit_e2e_memo; then fail "DEPLOY_ALLOW_DROP を付けても列が残っている"; fi
[ "$(sql "SELECT COUNT(*) FROM dtb_customer WHERE id = 900001" | tr -d '\r')" = 1 ] || fail "会員が消えた"
[ "$(sql "SELECT COUNT(*) FROM dtb_order WHERE id = 900001 AND payment_total = 12345" | tr -d '\r')" = 1 ] || fail "注文が消えた"
pages
endstep

step "deploy --remote（手元から送る。無くなったファイルが外れる）"
# ssh は、同じ機械の中でそのまま打つ偽物に差し替える（rsync もこれを通る）
away="$(mktemp -d)"; server="$PWD"
mkdir -p "$away/bin" "$away/temoto"
cat > "$away/bin/ssh" <<'SH'
#!/usr/bin/env bash
while [ "${1#-}" != "$1" ]; do case "$1" in -l | -p | -o | -i) shift 2 ;; *) shift ;; esac; done
shift; exec bash -c "$*"
SH
chmod +x "$away/bin/ssh"
git ls-files -z | rsync -a --from0 --files-from=- ./ "$away/temoto/"
g() { git -C "$away/temoto" -c user.name=e2e -c user.email=e2e@example.com "$@"; }
send() { (cd "$away/temoto" && PATH="$away/bin:$PATH" CONFIRM_DEPLOY="$proj" bin/deploy.sh --remote="sv:${server}" --push); }
d="$away/temoto/app/Customize/KitE2eSend"; mkdir -p "$d/naka"
echo kesu > "$d/naka/消す ファイル.txt"; echo naosu > "$d/naosu.txt"; echo oku > "$d/oku.txt"; echo hazusu > "$d/hazusu.txt"
git init -q --bare "$away/shop.git"
g init -q; g checkout -q -b main; g add -A; g commit -qm v1; g remote add origin "$away/shop.git"; g push -q origin main
send
sd=app/Customize/KitE2eSend
[ -f "$sd/naka/消す ファイル.txt" ] && [ -f "$sd/naosu.txt" ] || fail "送ったファイルが届いていない"
echo mise-de-naoshita > "$sd/naosu.txt"; echo mise-dake > "$sd/mise.txt"
g rm -q -r "app/Customize/KitE2eSend/naka" "app/Customize/KitE2eSend/naosu.txt"; g rm -q --cached app/Customize/KitE2eSend/hazusu.txt
g commit -qm v2; g push -q origin main
rc=0; send > send.log 2>&1 || rc=$?
cat send.log; [ "$rc" = 0 ] || fail "送る形の反映が通らなかった"
[ ! -e "$sd/naka" ] || fail "無くなったファイル（か空のフォルダ）が残っている"
[ -n "$(find var/deploy-prev -name '消す ファイル.txt')" ] || fail "外したファイルの控えが無い"
[ "$(cat "$sd/naosu.txt")" = mise-de-naoshita ] && grep -q 'サーバーで直されているので残します.*naosu.txt' send.log || fail "サーバーで直したファイルを残していない（か、知らせていない）"
[ -f "$sd/mise.txt" ] && [ -f "$sd/oku.txt" ] && [ -f "$sd/hazusu.txt" ] && [ -f .env ] || fail "残すはずのファイルが消えた"
[ -z "$(ls var/deploy-incoming)" ] || fail "置き場が片付いていない"
rm -rf send.log "$away" "$sd"
pages
endstep

step "本番の reset.sh は止まる"
if bin/reset.sh </dev/null; then fail "本番構成で reset.sh が通った"; fi
[ "$(sql "SELECT COUNT(*) FROM dtb_order WHERE id = 900001" | tr -d '\r')" = 1 ] || fail "注文が消えた"
endstep

echo
echo "[e2e] 通りました（${series} / ${engine}）"
