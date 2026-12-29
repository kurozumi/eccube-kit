# shellcheck shell=bash
# 買い換えたプラグイン（コードが変わったもの）へのデータの引き継ぎ。bin/upgrade.sh と bin/import.sh cutover が読む。
# 実際の仕事は plugin-replace.php。

# replace_parse <古い:新しい> … 形が正しければ 0
replace_parse() {
    case "$1" in *:*:*|:*|*:|*[!A-Za-z0-9_:]*) return 1 ;; *:*) ;; *) return 1 ;; esac
    [ "${1%%:*}" != "${1##*:}" ]
}

# replace_check <EC-CUBE のイメージ> <古いプラグインのフォルダ> <新しいプラグインのフォルダ>
#   表と列が同じなら 0。違えば何が違うかを出して 3、読めなければ 1。店にも DB にも触らない
replace_check() {
    local old new
    old="$(cd "$2" && pwd)" && new="$(cd "$3" && pwd)" || return 1
    docker run --rm --network none --user "$(id -u):$(id -g)" -v "$old:/old:ro" -v "$new:/new:ro" \
        -v "$PWD/bin/lib/plugin-replace.php:/kit-replace.php:ro" --entrypoint php "$1" /kit-replace.php check
}
