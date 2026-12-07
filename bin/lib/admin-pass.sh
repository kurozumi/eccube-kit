# 管理者のパスワードを人に決めてもらう（bin/init.sh と bin/admin-password.sh が使う）。
#
# 決まりは、配っている全部の系列で通るものにする。本体の決まりは系列で違い、
#   4.2 / 4.3 … 12 文字以上、半角の英字と数字を両方含む、空白なし（[!-~]）
#   4.4       … 15 文字以上、全角も空白も可
# なので「15 文字以上・半角・英字と数字を両方・空白なし」。init で入れたあと管理画面で変えるときも通る。
# インストールの fixtures は画面の検査を通らないので、ここで弾かないと短いものでも入ってしまう。
# ' は .env に単引用符で書く都合で使えない（compose が $ を展開しないよう単引用符にしている）。

# admin_pass_problem <パスワード> … 決まりに合わなければ理由を 1 行出す（合えば何も出さない）
admin_pass_problem() {
    local p="$1"
    local LC_ALL=C
    case "$p" in
        *[!!-~]*) echo "半角の英数字と記号だけにしてください（空白・全角は使えません）"; return ;;
        *\'*)     echo "' は使えません"; return ;;
    esac
    [ "${#p}" -ge 15 ]  || { echo "15 文字以上にしてください（いま ${#p} 文字）"; return; }
    [ "${#p}" -le 128 ] || { echo "128 文字以下にしてください"; return; }
    case "$p" in *[A-Za-z]*) ;; *) echo "英字を 1 文字以上入れてください"; return ;; esac
    case "$p" in *[0-9]*)    ;; *) echo "数字を 1 文字以上入れてください"; return ;; esac
}

# admin_pass_generate … 決まりに合う乱数のパスワード（20 文字。英字と数字を両方含むまで作り直す）
admin_pass_generate() {
    local p
    while :; do
        p="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-20)"
        [ -z "$(admin_pass_problem "$p")" ] && { printf '%s' "$p"; return; }
    done
}

# admin_pass_ask <空で Enter のときの説明> … 画面に出さずに 2 回聞き、ADMIN_PASS に入れる。
# 空のまま Enter なら ADMIN_PASS は空（呼び出し側が自動生成するか止める）。端末から読む。
admin_pass_ask() {
    local p1 p2 msg
    echo "       15 文字以上・半角・英字と数字を両方含む（空白と ' は使えません）。画面には出ません。"
    [ -n "${1:-}" ] && echo "       $1"
    while :; do
        printf '  パスワード: '; IFS= read -rs p1 </dev/tty; echo
        if [ -z "$p1" ]; then ADMIN_PASS=""; return 0; fi
        msg="$(admin_pass_problem "$p1")"
        if [ -n "$msg" ]; then echo "  → ${msg}。もう一度。"; continue; fi
        printf '  もう一度: '; IFS= read -rs p2 </dev/tty; echo
        if [ "$p1" != "$p2" ]; then echo "  → 1 回目と違います。最初から。"; continue; fi
        ADMIN_PASS="$p1"; return 0
    done
}

# admin_pass_can_ask … 人に聞けるか（端末から打たれているか）。CI・ssh のコマンド・出力を流し込む呼び出しでは聞かない
admin_pass_can_ask() { [ -t 0 ] && [ -t 1 ] && [ -r /dev/tty ]; }
