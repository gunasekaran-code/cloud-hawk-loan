<?php
// PDO connection singleton.

class Database
{
    private static ?PDO $pdo = null;

    /** The company database in use; null = the default one from config. */
    private static ?string $dbName = null;

    /** Table prefix of the company in use; empty for the default company. See TablePrefix. */
    private static string $prefix = '';

    /**
     * Point every query that follows at another company's database.
     * See Tenant — each registered company has a database of its own.
     */
    public static function useDb(string $name, string $prefix = ''): void
    {
        if ($name === self::name()) {
            self::$prefix = $prefix;
            if (self::$pdo instanceof PrefixedPdo) self::$pdo->tablePrefix = $prefix;
            return;
        }
        self::$dbName = $name;
        self::$prefix = $prefix;
        self::$pdo = null;
    }

    /** The table prefix in use (empty for the default company). */
    public static function prefix(): string
    {
        return self::$prefix;
    }

    /**
     * A company table's real name, for the few places that pass a table name
     * as a bound parameter (information_schema lookups), where the SQL rewrite
     * in TablePrefix cannot see it.
     */
    public static function table(string $name): string
    {
        return self::$prefix === '' ? $name : self::$prefix . $name;
    }

    /** Identifies the company in use: per-company caches and once-only markers key on this. */
    public static function scope(): string
    {
        return self::name() . (self::$prefix === '' ? '' : '#' . self::$prefix);
    }

    public static function name(): string
    {
        return self::$dbName ?? (string)config('db')['name'];
    }

    public static function pdo(): PDO
    {
        if (self::$pdo instanceof PDO) {
            return self::$pdo;
        }
        $d = config('db');
        $d['name'] = self::name();
        $charset = !empty($d['charset']) ? $d['charset'] : 'utf8mb4';
        $dsn = "mysql:host={$d['host']};port={$d['port']};dbname={$d['name']};charset={$charset}";
        try {
            self::$pdo = new PrefixedPdo($dsn, $d['user'], $d['pass'], [
                PDO::ATTR_ERRMODE            => PDO::ERRMODE_EXCEPTION,
                PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
                PDO::ATTR_EMULATE_PREPARES   => false,
                PDO::MYSQL_ATTR_INIT_COMMAND => "SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci",
            ]);
            self::$pdo->tablePrefix = self::$prefix;
            // SET NAMES already sets character_set_client, _connection and
            // _results *and* the collation. `SET CHARACTER SET utf8mb4` used to
            // follow it here and silently undid half of it: that statement
            // resets collation_connection to the DATABASE's own default
            // collation, not the charset's.
            //
            // Whether that mattered depended on the server. Locally the database
            // defaults to utf8mb4_unicode_ci, so nothing moved. On cPanel the
            // database defaults to utf8mb4_general_ci — and ALTER DATABASE is
            // usually denied to a shared-hosting user, so it stays that way —
            // which left every bound string at general_ci while every column the
            // schema created is unicode_ci. Comparing the two is illegal, and a
            // chit payout died on exactly that: "Illegal mix of collations
            // (utf8mb4_general_ci,COERCIBLE) and (utf8mb4_unicode_ci,COERCIBLE)".
            self::$pdo->exec("SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci");
            try {
                self::$pdo->exec("SET SESSION sql_mode=(SELECT REPLACE(@@sql_mode,'ONLY_FULL_GROUP_BY',''))");
            } catch (Throwable $e) {
                // Ignore if not supported
            }
        } catch (PDOException $e) {
            // A connection error carries the host, the database name and the
            // user it tried — which is not a thing to print for whoever is
            // looking at the screen when the server has a bad afternoon.
            error_log('Database connection failed: ' . $e->getMessage());
            // Only the driver's numeric code (1045 access denied, 1049 unknown
            // database, 2002 no server) — no host, user or name — so a live
            // failure can be told apart without opening a diagnostic page.
            json_error('Cannot reach the database right now. Please try again in a moment. (DB error ' . (int)($e->errorInfo[1] ?? 0 ?: $e->getCode()) . ')', 503);
        }
        return self::$pdo;
    }
}
