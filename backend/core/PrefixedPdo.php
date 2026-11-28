<?php
// See TablePrefix.
/** A connection that rewrites company table names for one prefix. */
class PrefixedPdo extends PDO
{
    public string $tablePrefix = '';

    public function prepare(string $query, array $options = []): PDOStatement|false
    {
        return parent::prepare(TablePrefix::rewrite($query, $this->tablePrefix, $this), $options);
    }

    public function query(string $query, ?int $fetchMode = null, mixed ...$fetchModeArgs): PDOStatement|false
    {
        $query = TablePrefix::rewrite($query, $this->tablePrefix, $this);
        return $fetchMode === null ? parent::query($query) : parent::query($query, $fetchMode, ...$fetchModeArgs);
    }

    public function exec(string $statement): int|false
    {
        return parent::exec(TablePrefix::rewrite($statement, $this->tablePrefix, $this));
    }
}
