#!/usr/bin/env bash
# 管理者のパスワードを入れ直す（忘れたとき・管理画面に入れないとき）。
#
#   使い方: bin/admin-password.sh            … ログイン ID admin のパスワードを聞いて入れ直す
#           bin/admin-password.sh <ログインID> … ほかの管理者
#
# 端末から打つ。パスワードは画面に出さずに 2 回聞き、.env にもどこにも残さない。
# 管理画面で変えるのと同じ決まり（15 文字以上・半角・英字と数字を両方。bin/lib/admin-pass.sh）。
# bin/init.sh は管理者のパスワードを .env に残さないので、忘れたときはこれで入れ直す。
# 本番でも使える（ec-cube コンテナが動いていること）。
set -euo pipefail
# -h / --help は先頭のコメント（この説明）をそのまま出す。AI や初めての人が最初に打つのはこれ
case "${1:-}" in -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;; esac
cd "$(dirname "$0")/.."
# shellcheck source=lib/admin-pass.sh
. "$(dirname "$0")/lib/admin-pass.sh"
# shellcheck source=lib/compose.sh
. "$(dirname "$0")/lib/compose.sh"
dc=(docker compose $(compose_files))
login="${1:-admin}"

if ! admin_pass_can_ask; then
    echo "[admin-password] 端末から打ってください（パスワードを画面に出さずに聞くため）。" >&2
    exit 1
fi
if [ -z "$("${dc[@]}" ps -q ec-cube 2>/dev/null)" ]; then
    echo "[admin-password] ec-cube が動いていません。先に起動してください。" >&2
    exit 1
fi

echo "[admin-password] 管理者（ログイン ID: ${login}）の新しいパスワードを決めてください。"
admin_pass_ask "何も打たずに Enter なら自動で作って表示します。"
from=typed
if [ -z "$ADMIN_PASS" ]; then ADMIN_PASS="$(admin_pass_generate)"; from=generated; fi

# パスワードは exec の環境変数で渡す（引数は ps に出る。exec の環境変数はこの 1 回のプロセスだけ）
verdict="$(ECCUBE_NEW_ADMIN_PASS="$ADMIN_PASS" ECCUBE_NEW_ADMIN_LOGIN="$login" \
    "${dc[@]}" exec -T -e ECCUBE_NEW_ADMIN_PASS -e ECCUBE_NEW_ADMIN_LOGIN ec-cube \
    runuser -u www-data -- php < "$(dirname "$0")/lib/admin-password-set.php" 2>&1 | tail -1 || true)"
case "$verdict" in
    OK)
        echo "[admin-password] 入れ直しました。"
        [ "$from" = generated ] && echo "  パスワード: ${ADMIN_PASS}  ← 自動で作りました。いま控えてください"
        exit 0 ;;
    NOTFOUND) echo "[admin-password] ログイン ID「${login}」の管理者がいません。" >&2 ;;
    SKIP)     echo "[admin-password] まだインストールされていません（bin/init.sh が先です）。" >&2 ;;
    *)        echo "[admin-password] 入れ直せませんでした: ${verdict}" >&2 ;;
esac
exit 1
