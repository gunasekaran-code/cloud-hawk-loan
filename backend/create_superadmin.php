<?php
// ============================================================
//  Create (or reset) the CloudHawk Super Admin account.
//
//  Command line only — there is deliberately no browser route to this:
//    php create_superadmin.php <email> <password> ["Full Name"]
//
//  Running it again with the same email resets that account's password and
//  makes sure it is still a Super Admin.
// ============================================================

if (php_sapi_name() !== 'cli') {
    http_response_code(404);
    exit;
}

require_once __DIR__ . '/bootstrap.php';

[$self, $email, $password, $name] = array_pad($argv, 4, null);
$email = strtolower(trim((string)$email));
$name  = trim((string)($name ?: 'CloudHawk Super Admin'));

if (!filter_var($email, FILTER_VALIDATE_EMAIL) || strlen((string)$password) < 8) {
    fwrite(STDERR, "Usage: php create_superadmin.php <email> <password (min 8 chars)> [\"Full Name\"]\n");
    exit(1);
}

License::ensureSchema();
$pdo  = Database::pdo();
$hash = password_hash((string)$password, PASSWORD_BCRYPT);

$existing = Profile::firstRaw(' WHERE LOWER(email) = ?', [$email]);
if ($existing) {
    $pdo->prepare("UPDATE profiles
                      SET password_hash = ?, role = 'admin', is_superadmin = 1, status = 'active', delflag = 0
                    WHERE id = ?")
        ->execute([$hash, $existing['id']]);
    echo "Updated Super Admin: $email\n";
} else {
    $id = uuid4();
    $pdo->prepare("INSERT INTO profiles (id, email, password_hash, full_name, role, is_superadmin, user_code, status)
                   VALUES (?, ?, ?, ?, 'admin', 1, 'FVX-SUP-0001', 'active')")
        ->execute([$id, $email, $hash, $name]);
    echo "Created Super Admin: $email\n";
}

$s = License::status();
echo "License: {$s['status']}" . ($s['expires_at'] ? " until {$s['expires_at']}" : '') . "\n";
