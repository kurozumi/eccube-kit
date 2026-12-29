<?php
/*
 * 買い換えたプラグイン（コードが変わったもの。Coupon4 → Coupon42 など）へ、DB の中の名前を読み替えて引き継ぐ。
 * bin/lib/plugin-replace.sh が動かす。
 *
 *   php plugin-replace.php check
 *     /old と /new（どちらもプラグインのフォルダ）のエンティティが、**同じ表と列**を使っているかを見る。DB は見ない。
 *     古いほうの表・列が 1 つでも新しいほうに無い・型が違えば、その行を出して 3。読めなければ 1。
 *     新しいほうに増えているのは構わない（スキーマの更新が足す）。
 *   php plugin-replace.php apply <古いコード>:<新しいコード>...
 *     EC-CUBE の置き場（/var/www/html）で。DB に残る古いコードを新しいコードに書き換える。
 *     書き換えた先のクラスやテンプレートが新しいプラグインに無ければ、何も書かずに止まる。
 *   php plugin-replace.php templates <古い>:<新しい>...   /t（app/template）に残る古いコードを書き換える。元の中身は /save に控える
 *     店が手を入れていない写し（/old/<古い> にあるものと同じ）は、新しいプラグイン（/new/<新しい>）の同じファイルに替える。
 *     手を入れてあるものは、中身を残して名前だけを書き換える
 *   php plugin-replace.php templates-undo                 /save の控えで /t を元に戻す
 *     プラグインには、ブロックやページのテンプレートを app/template へ写すものがある（公式のおすすめ商品など）。写しの中には
 *     repository('Plugin\\Recommend4\\Entity\\…') のように古いコードが書かれていて、残すとそのページが 500 になる。
 */
error_reporting(E_ALL & ~E_DEPRECATED);
$fail = static function (string $m, int $rc = 1): void { file_put_contents('php://stderr', $m . "\n"); exit($rc); };

/** 「名前(」から対になる「)」までの中身を全部拾う（アノテーションと属性のどちらも） */
function calls(string $s, string $name): array
{
    $out = [];
    if (!preg_match_all('/(?<![A-Za-z0-9_])' . $name . '\s*\(/', $s, $m, PREG_OFFSET_CAPTURE)) return [];
    foreach ($m[0] as [$t, $o]) {
        $start = $o + strlen($t); $depth = 1; $q = '';
        for ($i = $start, $n = strlen($s); $i < $n && $depth > 0; $i++) {
            $c = $s[$i];
            if ($q !== '') { if ($c === $q) $q = ''; continue; }
            if ($c === '"' || $c === "'") $q = $c;
            elseif ($c === '(') $depth++;
            elseif ($c === ')') $depth--;
        }
        $out[] = substr($s, $start, $i - $start - 1);
    }
    return $out;
}
function arg(string $call, string $key): ?string
{
    if (!preg_match('/(?<![A-Za-z0-9_])' . $key . '\s*[=:]\s*(?:"([^"]*)"|\'([^\']*)\'|\\\\?(?:\w+\\\\)*Types::(\w+))/', $call, $m)) return null;
    $v = strtolower(trim(end($m), '`"'));
    // Types::DATETIMETZ_MUTABLE は 'datetimetz'。_immutable も DB の型は同じ。**型だけ。** 名前の末尾は落とさない
    return $key === 'type' ? preg_replace('/_(im)?mutable$/', '', $v) : $v;
}
function has(string $s, string $name): bool { return (bool) preg_match('/(?:@|#\[|,|\\\\|\s)' . $name . '\b/', $s); }
function snake(string $s): string { return strtolower(preg_replace('/(?<=[a-z0-9])([A-Z])/', '_$1', $s)); }

/** PHP ファイル 1 つから、クラス（トレイト）と、マッピングの付いたプロパティを拾う: [クラスの注釈, クラス名, [プロパティ => 注釈]] */
function read_class(string $file): ?array
{
    $meta = ''; $class = null; $cmeta = ''; $props = []; $depth = 0; $vis = false; $attr = 0;
    $tokens = PhpToken::tokenize((string) file_get_contents($file));
    foreach ($tokens as $i => $t) {
        if ($attr > 0) {
            $meta .= $t->text;
            if ($t->text === '[' || $t->id === T_ATTRIBUTE) $attr++;
            elseif ($t->text === ']') $attr--;
            continue;
        }
        if ($t->id === T_ATTRIBUTE) { $meta .= ' ' . $t->text; $attr = 1; continue; }
        if ($t->id === T_DOC_COMMENT) { $meta .= ' ' . $t->text; continue; }
        if ($class === null) {
            if (in_array($t->id, [T_CLASS, T_TRAIT], true)) {
                for ($j = $i + 1; isset($tokens[$j]) && $tokens[$j]->id !== T_STRING; $j++);
                if (!isset($tokens[$j])) return null;
                $class = $tokens[$j]->text; $cmeta = $meta; $meta = '';
                $depth = 0;
            } elseif ($t->text === ';') { $meta = ''; }
            // if (!class_exists(...)) { class ... } で包む書き方があるので、クラスの前の波括弧は数えない
            continue;
        }
        if ($t->text === '{' || in_array($t->id, [T_CURLY_OPEN, T_DOLLAR_OPEN_CURLY_BRACES], true)) { $depth++; continue; }
        if ($t->text === '}') { $depth--; if ($depth === 0) break; if ($depth === 1) $meta = ''; continue; }
        if ($depth !== 1) continue;
        if (in_array($t->id, [T_PRIVATE, T_PROTECTED, T_PUBLIC, T_VAR], true)) { $vis = true; continue; }
        if (in_array($t->id, [T_FUNCTION, T_CONST], true)) { $vis = false; $meta = ''; continue; }
        if ($vis && $t->id === T_VARIABLE) { $props[substr($t->text, 1)] = $meta; $meta = ''; $vis = false; continue; }
        if ($t->text === ';') $meta = '';
    }
    return $class === null ? null : [$cmeta, $class, $props];
}

/** プラグインが使う表と列: ['表（または 本体のエンティティ）' => ['列' => '型']] */
function schema(string $dir): array
{
    $out = [];
    if (!is_dir("$dir/Entity")) return $out;
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator("$dir/Entity", FilesystemIterator::SKIP_DOTS));
    foreach ($it as $f) {
        if ($f->getExtension() !== 'php') continue;
        $rel = substr($f->getPathname(), strlen($dir) + 1);
        $c = read_class($f->getPathname());
        if ($c === null) continue;
        [$cm, $class, $props] = $c;
        if (has($cm, 'EntityExtension')) {
            $a = calls($cm, 'EntityExtension')[0] ?? '';
            if (!preg_match('/(\w+)(?:"|\'|::class)/', $a, $m)) throw new RuntimeException("$rel: 拡張する先のエンティティを読めません");
            $own = '本体の ' . $m[1];
        } elseif (has($cm, 'Entity')) {
            $tb = calls($cm, 'Table');
            $own = $tb ? arg($tb[0], 'name') : snake($class);
            if ($own === null) throw new RuntimeException("$rel: 表の名前を読めません");
        } else {
            continue;
        }
        $out[$own] ??= [];
        foreach ($props as $p => $m) {
            if (has($m, 'Column') && ($col = calls($m, 'Column')) || preg_match('/(?:@ORM\\\\|\[ORM\\\\)Column\b/', $m)) {
                $a = $col[0] ?? '';
                if (preg_match('/(?<!\w)name\s*[=:]/', $a) && arg($a, 'name') === null) throw new RuntimeException("$rel: \${$p} の列の名前を読めません");
                $out[$own][arg($a, 'name') ?? snake($p)] = arg($a, 'type') ?? '?';
                $col = [];
                continue;
            }
            $jt = calls($m, 'JoinTable');
            if ($jt) {
                $t = arg($jt[0], 'name');
                if ($t === null) throw new RuntimeException("$rel: \${$p} の中間の表の名前を読めません");
                $out[$t] ??= [];
                foreach (calls($m, '(?:Inverse)?JoinColumn') as $a) $out[$t][arg($a, 'name') ?? '?'] = '関連';
                continue;
            }
            if (has($m, 'ManyToMany') && !preg_match('/mappedBy/', $m)) throw new RuntimeException("$rel: \${$p} の中間の表の名前を読めません");
            $jc = calls($m, 'JoinColumn');
            if ($jc) { foreach ($jc as $a) $out[$own][arg($a, 'name') ?? snake($p) . '_id'] = '関連'; }
            elseif (has($m, 'ManyToOne') || (has($m, 'OneToOne') && !preg_match('/mappedBy/', $m))) $out[$own][snake($p) . '_id'] = '関連';
        }
    }
    ksort($out);
    return $out;
}

$cmd = $argv[1] ?? '';
if ($cmd === 'check') {
    try { $old = schema('/old'); $new = schema('/new'); } catch (Throwable $e) { $fail($e->getMessage()); }
    $bad = [];
    foreach ($old as $t => $cols) {
        if (!isset($new[$t])) { $bad[] = "{$t}: 新しいほうは使っていません"; continue; }
        foreach ($cols as $c => $type) {
            if (!isset($new[$t][$c])) $bad[] = "{$t} の {$c}: 新しいほうにありません";
            elseif ($type !== '?' && $new[$t][$c] !== '?' && $type !== $new[$t][$c]) $bad[] = "{$t} の {$c}: 型が違います（{$type} → {$new[$t][$c]}）";
        }
    }
    if ($bad) { echo implode("\n", $bad), "\n"; exit(3); }
    echo count($old), "\n";
    exit(0);
}

if ($cmd === 'templates' && $argc > 2) {
    $put = static function (string $to, string $body, string $like) use ($fail): void {
        // 持ち主は写す元に合わせる（管理画面が書き直せるように）
        if (!is_dir(dirname($to))) { mkdir(dirname($to), 0775, true); @chown(dirname($to), fileowner($like)); @chgrp(dirname($to), filegroup($like)); }
        $new = !is_file($to);
        if (file_put_contents($to, $body) === false) $fail("書けません: $to");
        if ($new) { @chown($to, fileowner($like)); @chgrp($to, filegroup($like)); }
    };
    $twigs = static function (string $dir): array {
        $out = [];
        foreach (new RecursiveIteratorIterator(new RecursiveDirectoryIterator($dir, FilesystemIterator::SKIP_DOTS)) as $f) {
            if ($f->isFile() && !$f->isLink() && $f->getExtension() === 'twig') $out[] = $f->getPathname();
        }
        sort($out);
        return $out;
    };
    $pairs = array_map(static fn ($p) => explode(':', $p), array_slice($argv, 2));
    // 古いプラグインに入っていたテンプレート: 中身の指紋 → 新しいプラグインの同じ場所のファイル
    $stock = [];
    foreach ($pairs as [$old, $new]) {
        if (!is_dir("/old/$old")) $fail("/old/$old がありません");
        foreach ($twigs("/old/$old") as $f) {
            $n = "/new/$new" . substr($f, strlen("/old/$old"));
            if (is_file($n)) $stock[$old][sha1_file($f)] = $n;
        }
    }
    // ページ管理で直したプラグインのページなど（app/template/<テーマ>/<コード>/…）は、新しいコードのフォルダへ写す
    foreach ($pairs as [$old, $new]) {
        foreach (glob("/t/*/$old", GLOB_ONLYDIR) ?: [] as $d) {
            foreach ($twigs($d) as $f) {
                $to = dirname($d) . "/$new" . substr($f, strlen($d));
                if (is_file($to)) continue;
                file_put_contents('/save/created.txt', substr($to, 3) . "\n", FILE_APPEND);
                $n = $stock[$old][sha1_file($f)] ?? null;
                $put($to, (string) file_get_contents($n ?? $f), $f);
                echo 'app/template/' . substr($to, 3), $n ? '' : '（店が直したもの。中身は古いまま運びました。画面を確かめてください）', "\n";
            }
        }
    }
    foreach ($twigs('/t') as $f) {
        $was = $s = (string) file_get_contents($f);
        foreach ($pairs as [$old, $new]) {
            if (str_contains($f, "/$old/")) continue 2;   // 古いほうの写しはそのまま残す
            $s = preg_replace('/(?<![A-Za-z0-9_])(Plugin\\\\+)' . $old . '(?=\\\\)/', '${1}' . $new, $s);
            $s = preg_replace('#(?<![A-Za-z0-9_])' . $old . '(?=/)#', $new, $s);
            $s = preg_replace('#(?<![A-Za-z0-9_])' . strtolower($old) . '(?=/)#', strtolower($new), $s);
        }
        // すぐ上で写したものは、控えではなく created.txt で消す
        $rel = substr($f, 3); $own = true;
        foreach ($pairs as [$old, $new]) {
            if (!str_contains($f, "/$new/") && basename($stock[$old][sha1($was)] ?? '') === basename($f)) { $s = (string) file_get_contents($stock[$old][sha1($was)]); $own = false; }
        }
        if ($s === $was) continue;
        if (in_array($rel, @file('/save/created.txt', FILE_IGNORE_NEW_LINES) ?: [], true)) { $put($f, $s, $f); continue; }
        if (!is_dir('/save/t/' . dirname($rel))) mkdir('/save/t/' . dirname($rel), 0755, true);
        if (file_put_contents("/save/t/$rel", $was) === false) $fail("控えられません: $rel");
        $put($f, $s, $f);
        echo "app/template/$rel", $own ? '（店が直したもの。名前だけ書き換えました。画面を確かめてください）' : '', "\n";
    }
    exit(0);
}
if ($cmd === 'templates-undo') {
    if (is_dir('/save/t')) {
        foreach (new RecursiveIteratorIterator(new RecursiveDirectoryIterator('/save/t', FilesystemIterator::SKIP_DOTS)) as $f) {
            if ($f->isFile() && file_put_contents('/t/' . substr($f->getPathname(), 8), (string) file_get_contents($f->getPathname())) === false) $fail('戻せません: ' . $f->getPathname());
        }
    }
    // 消すのは自分が作ったファイルだけ（空になったフォルダも片付ける）
    foreach (@file('/save/created.txt', FILE_IGNORE_NEW_LINES) ?: [] as $rel) {
        if (is_file("/t/$rel")) unlink("/t/$rel");
        for ($d = dirname("/t/$rel"); substr_count($d, '/') > 2 && @rmdir($d); $d = dirname($d));
    }
    exit(0);
}

if ($cmd !== 'apply' || $argc < 3) $fail('使い方: plugin-replace.php check | apply <古い>:<新しい>...');
chdir('/var/www/html');
require 'vendor/autoload.php';
$url = (string) getenv('DATABASE_URL');
$params = class_exists(Doctrine\DBAL\Tools\DsnParser::class)
    ? (new Doctrine\DBAL\Tools\DsnParser(['mysql' => 'pdo_mysql', 'postgresql' => 'pdo_pgsql', 'postgres' => 'pdo_pgsql', 'pgsql' => 'pdo_pgsql']))->parse($url)
    : ['url' => $url];
if (getenv('DATABASE_SERVER_VERSION')) $params['serverVersion'] = getenv('DATABASE_SERVER_VERSION');
$db = Doctrine\DBAL\DriverManager::getConnection($params);
$sm = method_exists($db, 'createSchemaManager') ? $db->createSchemaManager() : $db->getSchemaManager();
$tables = array_map(static fn ($t) => preg_replace('/^public\./', '', trim($t, '"`')), $sm->listTableNames());

// 古いコードが残る場所: [表, 主キー, 列, 形]。class = Plugin\<コード>\…、path = <コード>/…（テンプレート）
$places = [
    ['dtb_csv', 'id', 'entity_name', 'class'],
    ['dtb_order_item', 'id', 'processor_name', 'class'],
    ['dtb_payment', 'id', 'method_class', 'class'],
    ['dtb_page', 'id', 'file_name', 'path'],
    ['dtb_block', 'id', 'file_name', 'path'],
    ['dtb_mail_template', 'id', 'file_name', 'path'],
];
$todo = []; $bad = []; $renames = []; $say = [];
foreach (array_slice($argv, 2) as $pair) {
    [$old, $new] = explode(':', $pair);
    $row = $db->fetchAssociative('SELECT id, enabled, version FROM dtb_plugin WHERE code = ?', [$old]);
    if (!$row) { $bad[] = "{$old} は、この DB に入っていません"; continue; }
    if (!in_array($row['enabled'], [true, 1, '1', 't'], true)) { $bad[] = "{$old} は無効です。無効のままだと、足した列が消える対象になります。有効にしてから"; continue; }
    if ($db->fetchOne('SELECT COUNT(*) FROM dtb_plugin WHERE code = ?', [$new])) { $bad[] = "{$new} は、もうこの DB に入っています"; continue; }
    $dir = "app/Plugin/$new";
    $cj = json_decode((string) @file_get_contents("$dir/composer.json"), true) ?: [];
    if (($cj['extra']['code'] ?? '') !== $new) { $bad[] = "{$dir}/composer.json のコードが {$new} ではありません"; continue; }
    // 版は古いまま残す（bin/plugin.sh sync が、版の違いを見て新しいプラグインの更新処理を流す）。たまたま同じなら 0 にする。
    // source はストアの商品の番号。古い商品のままだと、ストアの更新が古いほうを指す
    $todo[] = ['UPDATE dtb_plugin SET code = ?, version = ?, source = ? WHERE id = ?',
        [$new, (string) $row['version'] === (string) ($cj['version'] ?? '') ? '0' : $row['version'], (string) ($cj['extra']['id'] ?? 0), $row['id']]];
    $n = 0;
    foreach ($places as [$t, $pk, $col, $kind]) {
        if (!in_array($t, $tables, true)) continue;
        foreach ($db->fetchFirstColumn("SELECT DISTINCT {$col} FROM {$t} WHERE {$col} LIKE ?", ['%' . $old . '%']) as $v) {
            // クラス名の区切りは、\ が 1 つのものと 2 つのものがある（dtb_csv は 2 つ）
            $re = $kind === 'class' ? '/^(\\\\*Plugin\\\\+)' . $old . '(?=\\\\)/' : '#^(@?)' . $old . '(?=/)#';
            $to = preg_replace_callback($re, static function ($m) use ($new) { return $m[1] . $new; }, $v, 1, $hit);
            if (!$hit) continue;
            // 本体の中のクラス名には、プラグインのコードを頭に付けたもの（Coupon4Processor など）もある。先を確かめる
            if ($kind === 'class') {
                $rel = preg_replace('/^Plugin\/[^\/]+\//', '', str_replace('\\', '/', preg_replace('/\\\\+/', '\\', ltrim($to, '\\'))));
                $ok = is_file("$dir/$rel.php");
                if (!$ok) {
                    $alt = str_replace($old, $new, $v);
                    $arel = preg_replace('/^Plugin\/[^\/]+\//', '', str_replace('\\', '/', preg_replace('/\\\\+/', '\\', ltrim($alt, '\\'))));
                    if (is_file("$dir/$arel.php")) { $to = $alt; $ok = true; }
                }
            } else {
                $p = preg_replace('#^@?[^/]+/#', '', $to);
                $ok = false;
                // @<コード>/… を本体が読むのは、この 2 か所だけ（EccubeExtension::configureTwigPaths）。
                // @ の無いほうは app/template/<テーマ>/<コード>/ も読む（店が直したものを templates が写してある）
                $dirs = $to[0] === '@' ? ["$dir/Resource/template", "app/template/plugin/$new"]
                    : ["$dir/Resource/template", $dir, ...(glob("app/template/*/$new", GLOB_ONLYDIR) ?: [])];
                foreach (array_map(static fn ($d) => "$d/$p", $dirs) as $c) $ok = $ok || is_file($c) || is_file("$c.twig");
            }
            if (!$ok) { $bad[] = "{$t}.{$col} の {$v}: 引き継ぐ先が {$new} にありません"; continue; }
            $todo[] = ["UPDATE {$t} SET {$col} = ? WHERE {$col} = ?", [$to, $v]];
            $n++;
        }
    }
    // プラグイン自身の migration の記録（plugin_migration_ などの表）。引き継がないと、当たっているものをもう一度流す
    $prefix = (new ReflectionClass(Eccube\Plugin\AbstractPluginManager::class))->getConstant('MIGRATION_TABLE_PREFIX');
    $from = $prefix . strtolower($old); $dest = $prefix . strtolower($new);
    if (in_array($from, $tables, true)) {
        if (in_array($dest, $tables, true)) { $bad[] = "{$dest} がもうあります"; continue; }
        $renames[] = [$from, $dest, "Plugin\\{$old}\\", "Plugin\\{$new}\\"];
    }
    $say[] = "{$old} → {$new}（ほかに書き換えた名前 {$n} 種類）";
}
if ($bad) $fail(implode("\n", $bad), 3);
$db->beginTransaction();
foreach ($todo as [$q, $a]) $db->executeStatement($q, $a);
foreach ($renames as [$from, , $a, $b]) {
    foreach ($db->fetchFirstColumn("SELECT version FROM {$from}") as $v) {
        if (str_starts_with($v, $a)) $db->executeStatement("UPDATE {$from} SET version = ? WHERE version = ?", [$b . substr($v, strlen($a)), $v]);
    }
}
$db->commit();
foreach ($renames as [$from, $dest]) $db->executeStatement("ALTER TABLE {$from} RENAME TO {$dest}");
echo implode("\n", $say), "\n";
