<?php
// One database, many companies: every company other than the default one keeps
// its tables in the same database under a prefix of its own, e.g.
// `t1a2b3c4d5_customers`. The app's SQL is written with the plain names
// (`customers`), so the connection rewrites each statement on the way to the
// server. The default company has no prefix and its SQL is never touched.
//
// What gets rewritten, outside string literals and comments:
//   - a company table name after FROM, JOIN, INTO, UPDATE, TABLE, REFERENCES,
//     or EXISTS (CREATE/DROP TABLE IF [NOT] EXISTS x);
//   - a company table name followed by a dot (`loans.id`);
//   - `ON x (` in CREATE INDEX;
//   - a constraint name after CONSTRAINT or DROP FOREIGN KEY, because foreign
//     key names have to be unique across the whole database;
//   - a string literal naming a company table after `TABLE_NAME =` /
//     `TABLE_NAME IN (`, or in SHOW TABLES LIKE '…'.
// Bound parameters cannot be seen here; code that passes a table name as a
// parameter wraps it in Database::table().

class TablePrefix
{
    /** Shared by the whole platform, never per company. */
    public const MASTER_TABLES = ['tenants', 'registrations', 'plans', 'payments', 'platform_settings'];

    /** A company prefix: `t` + the 10-hex tenant id + `_`. */
    public const PATTERN = '/^t[0-9a-f]{10}_/';

    private static ?array $tables = null;

    public static function forTenant(string $id): string
    {
        if (!preg_match('/^[0-9a-f]{10}$/', $id)) {
            throw new RuntimeException('Invalid company id');
        }
        return "t{$id}_";
    }

    /** True for the default company's own tables (the template), by name. */
    public static function isCompanyTable(string $name): bool
    {
        return !in_array($name, self::MASTER_TABLES, true)
            && !preg_match(self::PATTERN, $name)
            && $name !== 'license';
    }

    /**
     * The plain names of every company table: the default company's tables as
     * they are in the database, plus any CREATE TABLE seen since.
     */
    public static function tables(PDO $pdo): array
    {
        if (self::$tables === null) {
            self::$tables = [];
            $st = $pdo->query('SHOW TABLES');
            foreach ($st->fetchAll(PDO::FETCH_COLUMN, 0) as $t) {
                if (self::isCompanyTable((string)$t)) self::$tables[(string)$t] = true;
            }
        }
        return self::$tables;
    }

    public static function learn(string $name): void
    {
        if (self::$tables !== null && self::isCompanyTable($name)) self::$tables[$name] = true;
    }

    public static function rewrite(string $sql, string $prefix, PDO $pdo): string
    {
        if ($prefix === '') return $sql;
        $known = self::tables($pdo);

        $tokens = self::tokenize($sql);
        $sig = [];                       // indexes of significant tokens
        foreach ($tokens as $i => $t) {
            if ($t[0] !== 'ws' && $t[0] !== 'comment') $sig[] = $i;
        }

        $firstWords = [];
        foreach ($sig as $i) {
            if ($tokens[$i][0] !== 'word') break;
            $firstWords[] = strtoupper($tokens[$i][1]);
            if (count($firstWords) === 2) break;
        }
        $showTables = $firstWords === ['SHOW', 'TABLES'];
        $isCreate = ($firstWords[0] ?? '') === 'CREATE';
        // TABLE_NAME literals only mean a table in information_schema lookups;
        // elsewhere a column can be called table_name (recycle_bin has one).
        $infoSchema = stripos($sql, 'information_schema') !== false;

        $n = count($sig);
        for ($k = 0; $k < $n; $k++) {
            $i = $sig[$k];
            [$type, $text] = $tokens[$i];
            $prev  = $k > 0 ? $tokens[$sig[$k - 1]] : null;
            $prev2 = $k > 1 ? $tokens[$sig[$k - 2]] : null;
            $next  = $k + 1 < $n ? $tokens[$sig[$k + 1]] : null;
            $prevWord  = $prev && $prev[0] === 'word' ? strtoupper($prev[1]) : '';
            $prev2Word = $prev2 && $prev2[0] === 'word' ? strtoupper($prev2[1]) : '';

            if ($type === 'word' || $type === 'ident') {
                $name = $type === 'ident' ? substr($text, 1, -1) : $text;

                // Constraint names are database-wide.
                if ($prevWord === 'CONSTRAINT' || ($prevWord === 'KEY' && $prev2Word === 'FOREIGN'
                        && $k > 2 && strtoupper($tokens[$sig[$k - 3]][1]) === 'DROP')) {
                    if (!str_starts_with($name, $prefix)) $tokens[$i][1] = '`' . $prefix . $name . '`';
                    continue;
                }

                if ($type === 'word' && self::isKeyword($text)) continue;

                // A table created now is a company table from now on.
                if ($isCreate && ($prevWord === 'TABLE' || $prevWord === 'EXISTS') && self::isCompanyTable($name)) {
                    $known[$name] = true;
                    self::learn($name);
                }
                if (!isset($known[$name])) continue;

                $dotNext = $next && $next[0] === 'punct' && $next[1] === '.';
                // `db`.`table`: the part before the dot is a database, leave it.
                $afterDot = $prev && $prev[0] === 'punct' && $prev[1] === '.';
                if ($afterDot) continue;

                $byKeyword = in_array($prevWord, ['FROM', 'JOIN', 'INTO', 'TABLE', 'REFERENCES', 'EXISTS'], true)
                    || ($prevWord === 'UPDATE' && $prev2Word !== 'KEY')
                    || ($prevWord === 'ON' && $next && $next[1] === '(' && $isCreate);
                if ($byKeyword || $dotNext) {
                    $tokens[$i][1] = '`' . $prefix . $name . '`';
                }
                continue;
            }

            if ($type === 'string') {
                $value = self::unquote($text);
                if (!isset($known[$value])) continue;
                if (!$infoSchema && !$showTables) continue;
                $tableNameCtx = false;
                // TABLE_NAME = 'x'  /  TABLE_NAME IN ('x', 'y')
                for ($b = $k - 1, $steps = 0; $b >= 0 && $steps < 12; $b--, $steps++) {
                    $t = $tokens[$sig[$b]];
                    if ($t[0] === 'word' || $t[0] === 'ident') {
                        $w = strtoupper(trim($t[1], '`'));
                        if (str_ends_with($w, 'TABLE_NAME')) { $tableNameCtx = true; break; }
                        if ($w === 'IN') continue;
                        break;
                    }
                    if ($t[0] === 'string' || in_array($t[1], ['=', '(', ','], true)) continue;
                    break;
                }
                if (($infoSchema && $tableNameCtx) || ($showTables && $prevWord === 'LIKE')) {
                    $tokens[$i][1] = "'" . $prefix . $value . "'";
                }
            }
        }

        return implode('', array_column($tokens, 1));
    }

    private static function isKeyword(string $w): bool
    {
        static $kw = null;
        $kw ??= array_flip(['SELECT', 'FROM', 'WHERE', 'AND', 'OR', 'NOT', 'NULL', 'SET', 'VALUES', 'AS', 'ON',
            'IN', 'IS', 'LIKE', 'ORDER', 'BY', 'GROUP', 'LIMIT', 'OFFSET', 'JOIN', 'LEFT', 'RIGHT', 'INNER',
            'OUTER', 'UPDATE', 'DELETE', 'INSERT', 'INTO', 'TABLE', 'CREATE', 'ALTER', 'DROP', 'IF', 'EXISTS',
            'DUPLICATE', 'KEY', 'CASE', 'WHEN', 'THEN', 'ELSE', 'END', 'DISTINCT', 'HAVING', 'UNION', 'ALL']);
        return isset($kw[strtoupper($w)]);
    }

    private static function unquote(string $s): string
    {
        $q = $s[0];
        $body = substr($s, 1, -1);
        return str_replace([$q . $q, '\\' . $q], $q, $body);
    }

    /** @return array<int, array{0:string,1:string}> [type, text] */
    private static function tokenize(string $sql): array
    {
        $out = [];
        $len = strlen($sql);
        $i = 0;
        while ($i < $len) {
            $c = $sql[$i];
            if (ctype_space($c)) {
                $j = $i;
                while ($j < $len && ctype_space($sql[$j])) $j++;
                $out[] = ['ws', substr($sql, $i, $j - $i)];
                $i = $j;
            } elseif ($c === "'" || $c === '"') {
                $j = $i + 1;
                while ($j < $len) {
                    if ($sql[$j] === '\\') { $j += 2; continue; }
                    if ($sql[$j] === $c) {
                        if ($j + 1 < $len && $sql[$j + 1] === $c) { $j += 2; continue; }
                        break;
                    }
                    $j++;
                }
                $out[] = ['string', substr($sql, $i, $j - $i + 1)];
                $i = $j + 1;
            } elseif ($c === '`') {
                $j = strpos($sql, '`', $i + 1);
                $j = $j === false ? $len - 1 : $j;
                $out[] = ['ident', substr($sql, $i, $j - $i + 1)];
                $i = $j + 1;
            } elseif ($c === '#' || ($c === '-' && substr($sql, $i, 3) === '-- ')) {
                $j = strpos($sql, "\n", $i);
                $j = $j === false ? $len : $j;
                $out[] = ['comment', substr($sql, $i, $j - $i)];
                $i = $j;
            } elseif ($c === '/' && ($sql[$i + 1] ?? '') === '*') {
                $j = strpos($sql, '*/', $i + 2);
                $j = $j === false ? $len : $j + 2;
                $out[] = ['comment', substr($sql, $i, $j - $i)];
                $i = $j;
            } elseif (ctype_alnum($c) || $c === '_' || $c === '$') {
                $j = $i;
                while ($j < $len && (ctype_alnum($sql[$j]) || $sql[$j] === '_' || $sql[$j] === '$')) $j++;
                $out[] = ['word', substr($sql, $i, $j - $i)];
                $i = $j;
            } else {
                $out[] = ['punct', $c];
                $i++;
            }
        }
        return $out;
    }
}

