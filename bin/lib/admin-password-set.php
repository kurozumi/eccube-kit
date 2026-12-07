<?php
/*
 * 管理者のパスワードを入れ直す（bin/admin-password.sh が呼ぶ）。
 * パスワードは環境変数 ECCUBE_NEW_ADMIN_PASS、ログイン ID は ECCUBE_NEW_ADMIN_LOGIN で受け取る
 * （引数に置くと ps に出る。exec の環境変数はこの 1 回のプロセスにしか付かない）。
 * 出力は 1 語:
 *   OK       … 入れ直した
 *   NOTFOUND … そのログイン ID の管理者がいない
 *   SKIP     … インストールされていない
 *
 * 4.2 / 4.3 / 4.4 とも Member は algorithm: auto（migrate_from: legacy）なので、新しいパスワードは
 * Symfony の native（bcrypt / argon）で作れば通る。salt は native では使わないので空にする
 * （残すと legacy の HMAC として読まれる系列がある）。admin-password-check.php も格納形式で見分けている。
 */
$root = '/var/www/html';
if (!is_file("$root/vendor/autoload.php") || !is_file("$root/var/.eccube_installed")) { echo "SKIP\n"; exit(0); }
require "$root/vendor/autoload.php";
(new Symfony\Component\Dotenv\Dotenv())->bootEnv("$root/.env");
$pass = (string) getenv('ECCUBE_NEW_ADMIN_PASS');
$login = (string) (getenv('ECCUBE_NEW_ADMIN_LOGIN') ?: 'admin');
if ($pass === '') { fwrite(STDERR, "ECCUBE_NEW_ADMIN_PASS が空です\n"); exit(1); }
$kernel = new Eccube\Kernel($_SERVER['APP_ENV'] ?? 'prod', false);
$kernel->boot();
$em = $kernel->getContainer()->get('doctrine')->getManager();
$member = $em->getRepository(Eccube\Entity\Member::class)->findOneBy(['login_id' => $login]);
if (!$member) { echo "NOTFOUND\n"; exit(0); }
$member->setPassword((new Symfony\Component\PasswordHasher\Hasher\NativePasswordHasher())->hash($pass));
$member->setSalt(null);
$em->flush();
echo "OK\n";
