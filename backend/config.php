<?php
// ============================================================
//  Finvexa backend configuration
//  Adjust DB credentials to match your XAMPP MySQL setup.
// ============================================================

// Passwords and secrets live in config.local.php (git-ignored, never pushed).
// Environment variables still take priority over it.
$local = is_file(__DIR__ . '/config.local.php') ? require __DIR__ . '/config.local.php' : [];

$hostHeader = explode(':', $_SERVER['HTTP_HOST'] ?? '')[0];
$isLocal = in_array($hostHeader, ['localhost', '127.0.0.1', '::1'], true)
    || (php_sapi_name() === 'cli' && (stripos(PHP_OS, 'WIN') !== false || file_exists('D:\\xampp')));

$dbConfig = $isLocal ? [
    'host'    => getenv('DB_HOST') ?: '127.0.0.1',
    'port'    => (int)(getenv('DB_PORT') ?: 3306),
    'name'    => getenv('DB_NAME') ?: 'finvexa_db',
    'user'    => getenv('DB_USER') ?: 'root',
    'pass'    => getenv('DB_PASS') !== false ? getenv('DB_PASS') : ($local['db_pass_local'] ?? ''),
    'charset' => 'utf8mb4',
] : [
    'host'    => getenv('DB_HOST') ?: '127.0.0.1',
    'port'    => (int)(getenv('DB_PORT') ?: 3306),
    'name'    => getenv('DB_NAME') ?: 'cwhycofr_Demo_ChitFinance',
    'user'    => getenv('DB_USER') ?: 'cwhycofr_Demo_ChitFinance',
    'pass'    => getenv('DB_PASS') !== false ? getenv('DB_PASS') : ($local['db_pass_live'] ?? ''),
    'charset' => 'utf8mb4',
];

return [
    'db' => $dbConfig,

    // ---- Multi-company (SaaS) ----
    // `db.name` above is the default company (CloudHawk's own, where the Super
    // Admin lives) and the template every new company's database is cloned
    // from. The master database lists every company and pending sign-ups.
    // Same credentials; the DB user needs CREATE DATABASE permission.
    // Single database: the master tables (tenants, plans, payments,
    // platform_settings, registrations) sit in `db.name` alongside the company
    // data — no table names clash. Set MASTER_DB to split them out again.
    'master_db'        => getenv('MASTER_DB') ?: $dbConfig['name'],
    // Self sign-up (Start Free Trial). Set ALLOW_SIGNUP=0 to turn it off.
    'allow_signup'     => getenv('ALLOW_SIGNUP') !== '0',
    // Where each new company's data goes:
    //   'tables'   — inside the database above, as tables under a prefix of
    //                its own (t1a2b3c4d5_customers …). One database for every
    //                company; no CREATE DATABASE right needed (cPanel).
    //   'database' — a separate database per company, named
    //                tenant_db_prefix + id. Needs CREATE DATABASE.
    'tenant_storage'   => getenv('TENANT_STORAGE') ?: 'tables',
    // Local XAMPP: when SMTP is not set up, the sign-up verification code is
    // returned to the screen so registration can be tested. Never on a live host.
    'app_debug'        => $isLocal,
    'tenant_db_prefix' => getenv('TENANT_DB_PREFIX') ?: ($isLocal ? 'finvexa_t_' : 'cwhycofr_ft_ChitFinance'),
    'trial_days'       => (int)(getenv('TRIAL_DAYS') ?: 7),
    // Extra address for "new registration" alerts, on top of every Super Admin's own email.
    'superadmin_notify_email' => getenv('SUPERADMIN_NOTIFY_EMAIL') ?: '',

    // Secret used to sign JWTs. CHANGE THIS to a long random string in production.
    'jwt_secret' => getenv('JWT_SECRET') ?: ($local['jwt_secret'] ?? ''),
    'jwt_ttl'    => 60 * 60 * 24 * 7,   // 7 days

    // Allowed CORS origins. Use '*' to allow all origins during development & production.
    'cors_origins' => ['*'],

    // ---- Email (SMTP) for OTP delivery ----
    // For Gmail: host=smtp.gmail.com, port=587, username=<your gmail>,
    // password=<16-char App Password from Google Account > Security > App passwords>.
    // Leave username/password empty to disable email (falls back to demo OTP).
    'smtp' => [
        'host'       => getenv('SMTP_HOST') ?: 'smtp.gmail.com',
        'port'       => (int)(getenv('SMTP_PORT') ?: 587),
        'username'   => getenv('SMTP_USER') ?: 'cloudhawk001@gmail.com',   // e.g. yourname@gmail.com
        'password'   => getenv('SMTP_PASS') ?: ($local['smtp_pass'] ?? ''),   // 16-char Google App Password (NOT your normal password)
        'from_email' => getenv('SMTP_FROM_EMAIL') ?: 'cloudhawk001@gmail.com',   // usually same as username
        'from_name'  => getenv('SMTP_FROM_NAME') ?: 'NambikkaiFin By CloudHawk', // sender name
    ],

    // ---- SMS gateway for OTP delivery ----
    // provider: 'fast2sms' | 'msg91' | '' (empty disables SMS -> demo fallback).
    'sms' => [
        'provider'    => getenv('SMS_PROVIDER') ?: '',    // 'fast2sms' or 'msg91' — empty disables SMS (email-only OTP)
        'api_key'     => getenv('SMS_API_KEY') ?: '',     // gateway API key / authkey
        'sender_id'   => getenv('SMS_SENDER_ID') ?: '',   // approved sender ID (msg91) — optional for fast2sms
        'template_id' => getenv('SMS_TEMPLATE_ID') ?: '', // DLT template id (msg91) — optional
    ],
];
