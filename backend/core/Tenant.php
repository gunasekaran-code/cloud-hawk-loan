<?php
// ============================================================
//  Multi-company (SaaS) routing.
//
//  Every company that registers gets a MySQL database of its own
//  (`finvexa_t_<id>`), cloned table-for-table from the default database. Its
//  customers, loans and collections never share a table with anyone else's,
//  so none of the app's ~400 queries needed a company filter.
//
//  The master database (`finvexa_master`) holds:
//    tenants        one row per company: its database, owner, trial / plan
//    registrations  sign-ups waiting for their email verification code
//
//  Which database a request uses comes from the `tid` claim in its JWT,
//  resolved in bootstrap.php before anything touches the database. A token
//  without one (older sessions, the Super Admin) uses the default company.
// ============================================================

class Tenant
{
    public const DEFAULT_ID = 'default';

    private static ?PDO $master = null;
    private static ?array $current = null;
    private static bool $bootFailed = false;

    // ---------------------------------------------------------------- master

    private static function serverPdo(?string $db = null): PDO
    {
        $d = config('db');
        $dsn = "mysql:host={$d['host']};port={$d['port']};charset=utf8mb4" . ($db ? ";dbname=$db" : '');
        return new PDO($dsn, $d['user'], $d['pass'], [
            PDO::ATTR_ERRMODE            => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
            PDO::ATTR_EMULATE_PREPARES   => false,
            PDO::MYSQL_ATTR_INIT_COMMAND => "SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci",
        ]);
    }

    /** A connection to one company's data, prefixed tables and all. */
    public static function companyPdo(array $t): PDO
    {
        $d = config('db');
        $dsn = "mysql:host={$d['host']};port={$d['port']};dbname={$t['db_name']};charset=utf8mb4";
        $pdo = new PrefixedPdo($dsn, $d['user'], $d['pass'], [
            PDO::ATTR_ERRMODE            => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
            PDO::ATTR_EMULATE_PREPARES   => false,
            PDO::MYSQL_ATTR_INIT_COMMAND => "SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci",
        ]);
        $pdo->tablePrefix = (string)($t['table_prefix'] ?? '');
        return $pdo;
    }

    /** Companies live as prefixed tables in the one database (see TablePrefix). */
    public static function singleDb(): bool
    {
        return config('tenant_storage') !== 'database';
    }

    private static function ident(string $name): string
    {
        if (!preg_match('/^[A-Za-z0-9_]+$/', $name)) {
            throw new RuntimeException('Invalid database name');
        }
        return "`$name`";
    }

    public static function master(): PDO
    {
        if (self::$master) return self::$master;

        // Connect first, create only if that fails: on shared hosting (cPanel)
        // the DB user has no CREATE DATABASE right at all, and asking for one
        // "IF NOT EXISTS" is refused even when the database is already there.
        // If the master database cannot be reached or made, its tables live in
        // the default company database instead (no table names clash), so a
        // single-database host still works.
        $name = (string)config('master_db');
        $pdo  = null;
        try {
            $pdo = self::serverPdo($name);
        } catch (PDOException $e) {
            try {
                self::serverPdo()->exec('CREATE DATABASE IF NOT EXISTS ' . self::ident($name)
                    . ' CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci');
                $pdo = self::serverPdo($name);
            } catch (PDOException $e2) {
                error_log("Master database '$name' unavailable, using the default database: " . $e2->getMessage());
            }
        }
        if (!$pdo) {
            try {
                $pdo = self::serverPdo((string)config('db')['name']);
            } catch (PDOException $e) {
                error_log('Default database unavailable: ' . $e->getMessage());
                // Only the driver's numeric code (1045 access denied, 1049 unknown
                // database, 2002 no server) — no host, user or name — so a live
                // failure can be told apart without opening a diagnostic page.
                json_error('Cannot reach the database right now. Please try again in a moment. (DB error ' . (int)($e->errorInfo[1] ?? 0 ?: $e->getCode()) . ')', 503);
            }
        }

        $pdo->exec("CREATE TABLE IF NOT EXISTS tenants (
            id            VARCHAR(32)  NOT NULL PRIMARY KEY,
            company_name  VARCHAR(191) NOT NULL,
            db_name       VARCHAR(64)  NOT NULL UNIQUE,
            owner_name    VARCHAR(191) NULL,
            owner_email   VARCHAR(191) NULL,
            owner_mobile  VARCHAR(32)  NULL,
            plan          VARCHAR(16)  NOT NULL DEFAULT 'trial',
            trial_days    INT          NOT NULL DEFAULT 7,
            starts_at     DATETIME     NULL,
            expires_at    DATETIME     NULL,
            notes         TEXT         NULL,
            created_at    DATETIME     NULL,
            updated_at    DATETIME     NULL,
            updated_by    CHAR(36)     NULL,
            INDEX idx_tenants_owner_email (owner_email)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");

        $pdo->exec("CREATE TABLE IF NOT EXISTS registrations (
            email          VARCHAR(191) NOT NULL PRIMARY KEY,
            company_name   VARCHAR(191) NOT NULL,
            full_name      VARCHAR(191) NOT NULL,
            mobile         VARCHAR(32)  NULL,
            password_hash  VARCHAR(255) NOT NULL,
            code_hash      VARCHAR(255) NOT NULL,
            code_expires   DATETIME     NOT NULL,
            attempts       TINYINT UNSIGNED NOT NULL DEFAULT 0,
            send_count     INT          NOT NULL DEFAULT 1,
            last_sent_at   DATETIME     NOT NULL,
            created_at     DATETIME     NOT NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");

        // Subscription plans the Super Admin sells (Monthly, Yearly, …).
        $pdo->exec("CREATE TABLE IF NOT EXISTS plans (
            id            INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
            name          VARCHAR(100) NOT NULL,
            price         DECIMAL(12,2) NOT NULL DEFAULT 0,
            duration_days INT          NOT NULL DEFAULT 30,   -- 0 = no end date
            description   TEXT         NULL,
            is_active     TINYINT(1)   NOT NULL DEFAULT 1,
            created_at    DATETIME     NULL,
            updated_at    DATETIME     NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");

        // The plan a company is on; NULL while on the free trial or set by hand.
        if (!$pdo->query("SHOW COLUMNS FROM tenants LIKE 'plan_id'")->fetch()) {
            $pdo->exec("ALTER TABLE tenants ADD COLUMN plan_id INT UNSIGNED NULL AFTER plan");
        }

        // Companies kept inside one database (see TablePrefix) share db_name,
        // so it cannot be unique; table_prefix tells them apart.
        if (!$pdo->query("SHOW COLUMNS FROM tenants LIKE 'table_prefix'")->fetch()) {
            $pdo->exec("ALTER TABLE tenants ADD COLUMN table_prefix VARCHAR(32) NULL AFTER db_name");
        }
        if ($pdo->query("SHOW INDEX FROM tenants WHERE Key_name = 'db_name'")->fetch()) {
            $pdo->exec("ALTER TABLE tenants DROP INDEX db_name");
        }

        // Plan payments submitted by company admins, approved by the Super Admin.
        $pdo->exec("CREATE TABLE IF NOT EXISTS payments (
            id             INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
            tenant_id      VARCHAR(32)  NOT NULL,
            plan_id        INT UNSIGNED NULL,
            plan_name      VARCHAR(100) NOT NULL,
            amount         DECIMAL(12,2) NOT NULL DEFAULT 0,
            duration_days  INT          NOT NULL DEFAULT 0,
            method         VARCHAR(16)  NOT NULL DEFAULT 'upi',
            reference      VARCHAR(100) NOT NULL,
            proof          LONGTEXT     NULL,
            note           TEXT         NULL,
            status         VARCHAR(16)  NOT NULL DEFAULT 'pending',
            reject_reason  TEXT         NULL,
            submitted_by   CHAR(36)     NULL,
            submitted_name VARCHAR(191) NULL,
            submitted_email VARCHAR(191) NULL,
            created_at     DATETIME     NOT NULL,
            reviewed_at    DATETIME     NULL,
            reviewed_by    CHAR(36)     NULL,
            INDEX idx_payments_tenant (tenant_id),
            INDEX idx_payments_status (status)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");

        // Where companies pay: UPI ID, payee name, bank details (Super Admin sets these).
        // MEDIUMTEXT, not TEXT: an uploaded QR image is a base64 data URL and
        // TEXT stops at 64 KB, which a phone screenshot of a QR easily passes.
        $pdo->exec("CREATE TABLE IF NOT EXISTS platform_settings (
            `key`   VARCHAR(64) NOT NULL PRIMARY KEY,
            `value` MEDIUMTEXT  NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
        $col = $pdo->query("SHOW COLUMNS FROM platform_settings LIKE 'value'")->fetch();
        if ($col && stripos((string)$col['Type'], 'mediumtext') === false && stripos((string)$col['Type'], 'longtext') === false) {
            $pdo->exec("ALTER TABLE platform_settings MODIFY `value` MEDIUMTEXT NULL");
        }

        // CloudHawk's own company: never on a trial.
        $now = date('Y-m-d H:i:s');
        $pdo->prepare("INSERT IGNORE INTO tenants (id, company_name, db_name, plan, trial_days, starts_at, expires_at, created_at, updated_at)
                       VALUES (?, 'NambikkaiFin By CloudHawk', ?, 'active', 0, ?, NULL, ?, ?)")
            ->execute([self::DEFAULT_ID, (string)config('db')['name'], $now, $now, $now]);

        return self::$master = $pdo;
    }

    // --------------------------------------------------------------- lookup

    public static function find(string $id): ?array
    {
        $st = self::master()->prepare('SELECT * FROM tenants WHERE id = ?');
        $st->execute([$id]);
        return $st->fetch() ?: null;
    }

    /** Every company, newest first, the default one last. */
    public static function all(): array
    {
        return self::master()->query(
            "SELECT * FROM tenants ORDER BY (id = '" . self::DEFAULT_ID . "'), created_at DESC"
        )->fetchAll();
    }

    public static function current(): array
    {
        return self::$current ??= (self::find(self::DEFAULT_ID) ?? ['id' => self::DEFAULT_ID]);
    }

    public static function id(): string
    {
        return (string)(self::current()['id'] ?? self::DEFAULT_ID);
    }

    public static function isDefault(): bool
    {
        return self::id() === self::DEFAULT_ID;
    }

    /** Switch every following query to this company's database. */
    public static function set(string $id): bool
    {
        $row = self::find($id);
        if (!$row) return false;
        Database::useDb($row['db_name'], (string)($row['table_prefix'] ?? ''));
        self::$current = $row;
        License::reset();
        return true;
    }

    /** Called from bootstrap.php before the first query: pick the database from the token. */
    public static function boot(): void
    {
        $token = bearer_token();
        $claims = $token ? Jwt::decode($token) : null;
        $tid = is_array($claims) && !empty($claims['tid']) ? (string)$claims['tid'] : null;
        if ($tid === null || $tid === self::DEFAULT_ID) return;
        if (!self::set($tid)) {
            // Company removed. requireAuth() turns this into a 401; failing
            // here would skip the CORS headers the entry point sends next.
            self::$bootFailed = true;
        }
    }

    public static function bootFailed(): bool
    {
        return self::$bootFailed;
    }

    /**
     * Find which company an account belongs to, for requests that arrive
     * without a token (sign-in, forgot password, biometric sign-in).
     *
     * `$finder` runs once per company with that company's database selected
     * and returns something truthy on a match; the search stops there and
     * leaves that company selected. Returns the finder's result, or null with
     * the default company selected again.
     */
    public static function locate(callable $finder)
    {
        foreach (self::all() as $t) {
            if (!self::set($t['id'])) continue;
            try {
                $hit = $finder($t);
            } catch (\Throwable $e) {
                error_log("Tenant {$t['id']} lookup failed: " . $e->getMessage());
                $hit = null;
            }
            if ($hit) return $hit;
        }
        self::set(self::DEFAULT_ID);
        return null;
    }

    // ------------------------------------------------------------ provision

    /**
     * Create a new company: its own database cloned from the default one,
     * its settings row, its first admin login, and its trial in `tenants`.
     */
    /**
     * The platform brand every company's sidebar shows: the name and logo in
     * CloudHawk's own company settings, which only the Super Admin edits.
     * `version` changes whenever either does, so clients re-fetch the logo
     * (a data URL, often large) only when it actually changed.
     */
    public static function brand(bool $withLogo = false): array
    {
        static $cache = null;
        if ($cache === null) {
            $db = self::ident((string)config('db')['name']);
            try {
                $row = self::master()->query("SELECT company_name, logo_url FROM $db.settings LIMIT 1")->fetch() ?: [];
            } catch (\Throwable $e) {
                $row = [];
            }
            $name = trim((string)($row['company_name'] ?? '')) ?: 'NambikkaiFin By CloudHawk';
            $logo = trim((string)($row['logo_url'] ?? ''));
            $cache = ['name' => $name, 'logo_url' => $logo, 'version' => substr(md5($name . '|' . $logo), 0, 12)];
        }
        return $withLogo ? $cache : ['name' => $cache['name'], 'version' => $cache['version']];
    }

    /** Edit a company's own record: name and owner contact details. */
    public static function updateDetails(string $id, array $fields, ?string $by): void
    {
        $allowed = ['company_name', 'owner_name', 'owner_email', 'owner_mobile', 'notes'];
        $set = [];
        $binds = [];
        foreach ($allowed as $col) {
            if (!array_key_exists($col, $fields)) continue;
            $set[] = "`$col` = ?";
            $binds[] = $fields[$col];
        }
        if (!$set) return;
        $before = self::find($id);
        $set[] = '`updated_by` = ?';
        $binds[] = $by;
        $set[] = '`updated_at` = ?';
        $binds[] = date('Y-m-d H:i:s');
        $binds[] = $id;
        self::master()->prepare('UPDATE tenants SET ' . implode(', ', $set) . ' WHERE id = ?')->execute($binds);
        if (!$before) return;

        try {
            $db = self::companyPdo($before);

            // The company name the app shows comes from that company's settings row.
            if (array_key_exists('company_name', $fields)) {
                $db->prepare('UPDATE settings SET company_name = ?')->execute([$fields['company_name']]);
            }

            // The owner's own login shows their name in the sidebar, so a name
            // (or mobile) the Super Admin corrects here is carried onto it.
            // The login is found by the email they registered with.
            $loginEmail = strtolower((string)($before['owner_email'] ?? ''));
            if ($id !== self::DEFAULT_ID && $loginEmail !== '') {
                if (!empty($fields['owner_name'])) {
                    $db->prepare("UPDATE profiles SET full_name = ? WHERE LOWER(email) = ? AND role = 'admin'")
                       ->execute([$fields['owner_name'], $loginEmail]);
                }
                if (!empty($fields['owner_mobile'])) {
                    // Mobile is also a sign-in identifier: never give it to a
                    // second account in the same company.
                    $taken = $db->prepare('SELECT COUNT(*) FROM profiles WHERE mobile = ? AND LOWER(email) <> ?');
                    $taken->execute([$fields['owner_mobile'], $loginEmail]);
                    if (!(int)$taken->fetchColumn()) {
                        $db->prepare("UPDATE profiles SET mobile = ? WHERE LOWER(email) = ? AND role = 'admin'")
                           ->execute([$fields['owner_mobile'], $loginEmail]);
                    }
                }
            }
        } catch (\Throwable $e) {
            error_log("Could not copy company {$id} details into its database: " . $e->getMessage());
        }
    }

    /**
     * Delete a company for good: its database (every customer, loan and
     * collection in it) and its row here. Cannot be undone.
     */
    public static function remove(string $id): void
    {
        if ($id === self::DEFAULT_ID) {
            throw new RuntimeException("CloudHawk's own company cannot be deleted.");
        }
        $t = self::find($id);
        if (!$t) return;
        $prefix = (string)($t['table_prefix'] ?? '');
        if ($prefix !== '') {
            self::dropPrefixed($t['db_name'], $prefix);
        } elseif ($t['db_name'] !== (string)config('db')['name']) {
            self::serverPdo()->exec('DROP DATABASE IF EXISTS ' . self::ident($t['db_name']));
        }
        self::master()->prepare('DELETE FROM payments WHERE tenant_id = ?')->execute([$id]);
        self::master()->prepare('DELETE FROM tenants WHERE id = ?')->execute([$id]);
    }

    /** Drop one company's prefixed tables, and nothing else. */
    private static function dropPrefixed(string $db, string $prefix): void
    {
        if (!preg_match(TablePrefix::PATTERN, $prefix)) {
            throw new RuntimeException('Invalid company table prefix');
        }
        $pdo = self::serverPdo($db);
        $pdo->exec('SET FOREIGN_KEY_CHECKS = 0');
        foreach ($pdo->query('SHOW TABLES')->fetchAll(PDO::FETCH_COLUMN, 0) as $table) {
            if (str_starts_with((string)$table, $prefix)) {
                $pdo->exec('DROP TABLE IF EXISTS ' . self::ident((string)$table));
            }
        }
        $pdo->exec('SET FOREIGN_KEY_CHECKS = 1');
    }

    public static function provision(array $reg, int $trialDays): array
    {
        $master   = self::master();
        $template = (string)config('db')['name'];
        $single   = self::singleDb();
        do {
            $id = bin2hex(random_bytes(5));
            $db = $single ? $template : config('tenant_db_prefix') . $id;
        } while (self::find($id));
        $prefix = $single ? TablePrefix::forTenant($id) : '';

        $server = self::serverPdo();
        if (!$single) {
            $server->exec('CREATE DATABASE ' . self::ident($db) . ' CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci');
        }

        try {
            // Structure only, straight from the live default company's tables,
            // so every column every migration ever added comes along. In one
            // database the copies are written under the new company's prefix
            // (the connection renames tables and constraints as it goes).
            $target = self::companyPdo(['db_name' => $db, 'table_prefix' => $prefix]);
            $target->exec('SET FOREIGN_KEY_CHECKS = 0');
            $tables = $server->query("SHOW FULL TABLES FROM " . self::ident($template) . " WHERE Table_type = 'BASE TABLE'")
                             ->fetchAll(PDO::FETCH_NUM);
            foreach ($tables as [$table]) {
                // Platform tables, other companies' tables, the legacy trial table.
                if (!TablePrefix::isCompanyTable((string)$table)) continue;
                $create = $server->query('SHOW CREATE TABLE ' . self::ident($template) . '.' . self::ident($table))
                                 ->fetch(PDO::FETCH_NUM)[1];
                $target->exec(preg_replace('/\sAUTO_INCREMENT=\d+/', '', $create));
            }
            $target->exec('SET FOREIGN_KEY_CHECKS = 1');

            $now = date('Y-m-d H:i:s');
            $target->prepare("INSERT INTO settings (id, company_name, updated_at) VALUES (?, ?, ?)")
                   ->execute([uuid4(), $reg['company_name'], $now]);

            $adminId = uuid4();
            $target->prepare("INSERT INTO profiles (id, email, password_hash, full_name, mobile, role, user_code, status, created_at)
                              VALUES (?, ?, ?, ?, ?, 'admin', 'FVX-ADM-0001', 'active', ?)")
                   ->execute([$adminId, $reg['email'], $reg['password_hash'], $reg['full_name'], $reg['mobile'] ?: null, $now]);

            $master->prepare("INSERT INTO tenants
                (id, company_name, db_name, table_prefix, owner_name, owner_email, owner_mobile, plan, trial_days, starts_at, expires_at, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, 'trial', ?, ?, ?, ?, ?)")
                ->execute([
                    $id, $reg['company_name'], $db, $prefix !== '' ? $prefix : null, $reg['full_name'], $reg['email'], $reg['mobile'] ?: null,
                    $trialDays, $now, date('Y-m-d H:i:s', strtotime("+$trialDays days")), $now, $now,
                ]);
        } catch (\Throwable $e) {
            try {
                if ($single) self::dropPrefixed($db, $prefix);
                else $server->exec('DROP DATABASE IF EXISTS ' . self::ident($db));
            } catch (\Throwable $ignored) {}
            throw $e;
        }

        return self::find($id) + ['admin_id' => $adminId];
    }
}
