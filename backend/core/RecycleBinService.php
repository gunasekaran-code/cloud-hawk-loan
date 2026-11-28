<?php
// ============================================================
//  RecycleBinService — soft-delete archive for every table.
//
//  Every DELETE that goes through ResourceController is snapshotted here
//  first, whoever performed it (admin, agent, or customer). The admin panel
//  can then restore the record or purge it for good.
//
//  Two things this deliberately does NOT do the easy way:
//
//  1. It reads the doomed rows RAW, straight from PDO, rather than reusing the
//     model's cast rows. Model::select() strips $hidden columns, so archiving
//     those would silently drop profiles.password_hash and restore a user who
//     could never log in again.
//
//  2. It follows ON DELETE CASCADE foreign keys and archives the children too.
//     Deleting a chit group takes its members, schedules and payments with it
//     at the database level; restoring only the parent would bring back an
//     empty shell.
// ============================================================

class RecycleBinService
{
    /** Guard against a pathological FK graph. */
    private const MAX_DEPTH = 3;

    /** Columns worth showing as a human label, best first. */
    private const LABEL_COLUMNS = [
        'full_name', 'member_name', 'customer_name', 'group_name', 'title',
        'loan_number', 'fund_number', 'group_number', 'receipt_number',
        'name', 'email', 'category',
    ];

    /**
     * Archive rows that are about to be deleted.
     * Must be called BEFORE the DELETE runs.
     *
     * $extraChildren is for rows that belong together without a foreign key
     * saying so. A fund payout and a chit prize each keep the id of the
     * `account_ledger` cash_out they wrote, but nothing in the schema points
     * the other way, so the cascade walk cannot find them. Deleting the receipt
     * has to take the payout record with it — otherwise the money returns to
     * Cash In Hand while the payout still claims to have been paid — and
     * restoring has to bring both back together. Given the row being archived,
     * it returns `[childTable => [rows]]`.
     */
    public static function capture(string $table, array $rows, array $claims, ?callable $extraChildren = null): void
    {
        if ($table === 'recycle_bin' || !$rows) return;

        try {
            $pdo = Database::pdo();
            $ins = $pdo->prepare(
                "INSERT INTO recycle_bin
                   (id, table_name, record_id, label, payload, child_count,
                    deleted_by, deleted_by_name, deleted_by_role)
                 VALUES (?,?,?,?,?,?,?,?,?)"
            );

            $actorId   = $claims['sub'] ?? null;
            $actorRole = strtolower(trim((string)($claims['role'] ?? '')));
            $actorName = null;
            if ($actorId) {
                $p = Profile::firstRaw(' WHERE id = ?', [$actorId]);
                $actorName = $p['full_name'] ?? null;
            }

            foreach ($rows as $row) {
                $id = $row['id'] ?? null;
                if ($id === null) continue;

                $raw = self::rawRow($table, $id);
                if ($raw === null) continue;

                $children = self::cascadeChildren($table, $id, 0);

                if ($extraChildren) {
                    foreach ((array)$extraChildren($raw) as $childTable => $childRows) {
                        if (!$childRows) continue;
                        $children[$childTable] = array_merge($children[$childTable] ?? [], $childRows);
                    }
                }

                self::attachLedgerRows($table, $raw, $children);

                $childCount = 0;
                foreach ($children as $kids) $childCount += count($kids);

                $payload = json_encode(
                    ['table' => $table, 'row' => $raw, 'children' => $children],
                    JSON_UNESCAPED_UNICODE
                );
                if ($payload === false) continue;

                $ins->execute([
                    uuid4(),
                    $table,
                    (string)$id,
                    self::labelFor($table, $raw),
                    $payload,
                    $childCount,
                    $actorId,
                    $actorName,
                    $actorRole ?: null,
                ]);
            }
        } catch (\Throwable $e) {
            // Archiving must never block the delete the user asked for.
        }
    }

    /**
     * Put a record back. Returns [ok, message].
     * The parent goes in first so the children's foreign keys resolve.
     */
    public static function restore(array $entry): array
    {
        $payload = json_decode((string)($entry['payload'] ?? ''), true);
        if (!is_array($payload) || empty($payload['table']) || empty($payload['row'])) {
            return [false, 'This entry has no usable snapshot to restore.'];
        }

        $pdo = Database::pdo();
        $table = (string)$payload['table'];

        if (!self::tableExists($table)) {
            return [false, "The table `$table` no longer exists."];
        }

        try {
            $pdo->beginTransaction();

            // Upsert, not insert: a soft-deleted row (customers.delflag = 1)
            // is still physically there, so INSERT IGNORE would quietly do
            // nothing and report success while the record stayed hidden.
            self::insertRaw($table, $payload['row'], true);

            foreach (($payload['children'] ?? []) as $childTable => $childRows) {
                if (!self::tableExists($childTable)) continue;
                foreach ($childRows as $childRow) {
                    // Upsert here too: a soft-deleted parent flags its children
                    // rather than removing them, so they are still present and a
                    // plain insert would leave them flagged and invisible.
                    self::insertRaw($childTable, $childRow, true);
                }
            }

            $pdo->prepare("UPDATE recycle_bin SET restored_at = NOW() WHERE id = ?")
                ->execute([$entry['id']]);

            $pdo->commit();
        } catch (\Throwable $e) {
            if ($pdo->inTransaction()) $pdo->rollBack();
            // The usual cause is a parent that was itself deleted afterwards.
            return [false, 'Could not restore: ' . safe_db_message($e)];
        }

        // The rows are back; the figures computed from them are not. Done
        // after the commit so a resync problem can never roll back a restore
        // that already succeeded.
        $stale = self::resync($table, $payload['row'], $payload['children'] ?? []);

        return $stale
            ? [true, 'Restored, but some totals could not be refreshed — open the record to recalculate.']
            : [true, 'Restored.'];
    }

    /**
     * Bring derived figures back in line with the rows just restored.
     *
     * The bin puts raw rows back exactly as they were, which is right for the
     * record but leaves every denormalised figure computed from it stale.
     * Restoring a collection returned the receipt without moving the loan's
     * `outstanding_balance`, so the same ₹1,300 was counted in Cash In Hand and
     * in Outstanding Money Lent at once — the delete had correctly pushed the
     * balance up, and nothing pushed it back down.
     *
     * Deletes have always resynced, because they go through
     * ResourceController::destroy() and its afterWrite hook. A restore never
     * touches a controller, so it has to do the same work itself.
     *
     * @return bool true if any recalculation failed.
     */
    private static function resync(string $table, array $row, array $children): bool
    {
        // The parent and everything that came back with it, flattened, so a
        // restored loan resyncs from its collections as well as from itself.
        $all = [[$table, $row]];
        foreach ($children as $childTable => $childRows) {
            foreach ($childRows as $childRow) {
                if (is_array($childRow)) $all[] = [(string)$childTable, $childRow];
            }
        }

        $loanIds = $customerIds = $memberIds = $groupIds = $fundIds = [];
        foreach ($all as [$t, $r]) {
            switch ($t) {
                // A fund's collected_amount and status are derived from its
                // deposits less anything a partial closure handed back, so
                // restoring either side has to re-derive them.
                case 'fund_payments':
                case 'fund_payouts':
                    $fundIds[] = $r['fund_id'] ?? null;
                    break;

                case 'chit_auctions':
                    $groupIds[] = $r['group_id'] ?? null;
                    break;

                case 'loans':
                    $loanIds[]     = $r['id'] ?? null;
                    $customerIds[] = $r['customer_id'] ?? null;
                    break;
                case 'collections':
                case 'repayment_schedule':
                    $loanIds[]     = $r['loan_id'] ?? null;
                    $customerIds[] = $r['customer_id'] ?? null;
                    break;
                case 'customers':
                    $customerIds[] = $r['id'] ?? null;
                    break;
                case 'chit_groups':
                    $groupIds[]  = $r['id'] ?? null;
                    break;
                case 'chit_members':
                    $memberIds[] = $r['id'] ?? null;
                    $groupIds[]  = $r['group_id'] ?? null;
                    break;
                case 'chit_payments':
                case 'chit_passbook':
                case 'chit_schedules':
                    $memberIds[] = $r['member_id'] ?? null;
                    $groupIds[]  = $r['group_id'] ?? null;
                    break;
            }
        }

        $clean = fn(array $v) => array_values(array_unique(array_filter($v)));
        $loanIds     = $clean($loanIds);
        $customerIds = $clean($customerIds);
        $memberIds   = $clean($memberIds);
        $groupIds    = $clean($groupIds);
        $fundIds     = $clean($fundIds);

        $failed = false;
        $step = function (callable $fn) use (&$failed) {
            try {
                $fn();
            } catch (\Throwable $e) {
                $failed = true;
                error_log('RecycleBinService::resync step failed: ' . $e->getMessage());
            }
        };

        // Loans first: the repayment schedule and outstanding balance are what
        // Outstanding Money Lent is summed from. syncMany also refreshes the
        // loan_status of the customers behind those loans.
        if ($loanIds) $step(fn() => LoanRecalc::syncMany($loanIds));

        // A restored group's members are found by the group, so members
        // restored with their group are covered either way.
        foreach ($groupIds as $g) $step(fn() => ChitPassbookService::syncGroup((string)$g));
        if ($memberIds) $step(fn() => ChitPassbookService::syncMembers($memberIds));
        foreach ($groupIds as $g) $step(fn() => ChitPassbookService::recalcGroupTotals((string)$g));

        // Restoring a customer with no loans still has to move them off the
        // 'none' their directory row was left showing.
        if ($customerIds) $step(fn() => Customer::recalcLoanStatus($customerIds));

        // A restored deposit puts the fund's running total back up, and may
        // take it back to `matured`; a restored payout freezes it again.
        foreach ($fundIds as $f) {
            $step(fn() => FundService::recalc(Database::pdo(), (string)$f));
        }

        return $failed;
    }

    // ── internals ────────────────────────────────────────────────────

    /**
     * Pull in the `account_ledger` rows this set is counted from.
     *
     * Cash In Hand does not sum `chit_payments`, `chit_auctions` or
     * `fund_payouts`. Each of those wrote a cash-book row and kept only its
     * id, and that row is where the money is. No foreign key points back, so
     * the cascade walk cannot reach them: a restored chit group came back with
     * its contributions listed and none of the cash — and the delete before it
     * had left the cash in the book with no record to explain it.
     *
     * The snapshot is taken before anything is flagged, so the rows archived
     * here still read delflag = 0 and the restore's upsert un-flags them.
     */
    private static function attachLedgerRows(string $table, array $parent, array &$children): void
    {
        // Deleting a ledger row is the other direction, and belongs to
        // AccountLedger::softDeleteMany() — which archives the payout record as
        // a child of the receipt. Following the link from here as well would
        // put the receipt inside its own snapshot.
        if ($table === 'account_ledger') return;

        $seen = [];
        foreach ($children['account_ledger'] ?? [] as $r) {
            if (!empty($r['id'])) $seen[(string)$r['id']] = true;
        }

        $wanted  = [];
        $collect = function (string $t, array $row) use (&$wanted, $seen) {
            $col = LEDGER_LINKED_TABLES[$t] ?? null;
            if ($col === null) return;
            $id = $row[$col] ?? null;
            if (is_string($id) && $id !== '' && empty($seen[$id])) $wanted[$id] = $id;
        };

        $collect($table, $parent);
        foreach ($children as $childTable => $rows) {
            foreach ((array)$rows as $row) {
                if (is_array($row)) $collect((string)$childTable, $row);
            }
        }
        if (!$wanted) return;

        try {
            $ph = implode(',', array_fill(0, count($wanted), '?'));
            $st = Database::pdo()->prepare("SELECT * FROM `account_ledger` WHERE `id` IN ($ph)");
            $st->execute(array_values($wanted));
            $rows = $st->fetchAll(PDO::FETCH_ASSOC);
            if ($rows) {
                $children['account_ledger'] = array_merge($children['account_ledger'] ?? [], $rows);
            }
        } catch (\Throwable $e) {
            // A receipt that cannot be read must not stop the record being archived.
        }
    }

    private static function rawRow(string $table, $id): ?array
    {
        $st = Database::pdo()->prepare("SELECT * FROM `$table` WHERE `id` = ? LIMIT 1");
        $st->execute([$id]);
        $row = $st->fetch(PDO::FETCH_ASSOC);
        return $row === false ? null : $row;
    }

    /**
     * Rows in other tables that the database will delete along with this one.
     * Keyed by table name; nested cascades are flattened into the same map.
     */
    private static function cascadeChildren(string $table, $id, int $depth): array
    {
        if ($depth >= self::MAX_DEPTH) return [];

        $out = [];
        foreach (self::cascadeLinks($table) as $link) {
            $childTable = $link['TABLE_NAME'];
            $childCol   = $link['COLUMN_NAME'];
            if ($childTable === 'recycle_bin') continue;

            $st = Database::pdo()->prepare("SELECT * FROM `$childTable` WHERE `$childCol` = ?");
            $st->execute([$id]);
            $kids = $st->fetchAll(PDO::FETCH_ASSOC);
            if (!$kids) continue;

            $out[$childTable] = array_merge($out[$childTable] ?? [], $kids);

            foreach ($kids as $kid) {
                if (empty($kid['id'])) continue;
                foreach (self::cascadeChildren($childTable, $kid['id'], $depth + 1) as $t => $rows) {
                    $out[$t] = array_merge($out[$t] ?? [], $rows);
                }
            }
        }
        return $out;
    }

    /** FK columns in other tables that point here with ON DELETE CASCADE. */
    private static function cascadeLinks(string $table): array
    {
        static $cache = [];
        if (isset($cache[$table])) return $cache[$table];

        try {
            $st = Database::pdo()->prepare(
                "SELECT k.TABLE_NAME, k.COLUMN_NAME
                 FROM information_schema.REFERENTIAL_CONSTRAINTS rc
                 JOIN information_schema.KEY_COLUMN_USAGE k
                   ON k.CONSTRAINT_NAME = rc.CONSTRAINT_NAME
                  AND k.CONSTRAINT_SCHEMA = rc.CONSTRAINT_SCHEMA
                 WHERE rc.CONSTRAINT_SCHEMA = DATABASE()
                   AND rc.REFERENCED_TABLE_NAME = ?
                   AND rc.DELETE_RULE = 'CASCADE'"
            );
            $st->execute([Database::table($table)]);
            // Back to plain names: the SQL that uses them adds the prefix itself.
            $pfx = Database::prefix();
            $cache[$table] = array_map(function ($r) use ($pfx) {
                if ($pfx !== '' && str_starts_with((string)$r['TABLE_NAME'], $pfx)) {
                    $r['TABLE_NAME'] = substr((string)$r['TABLE_NAME'], strlen($pfx));
                }
                return $r;
            }, $st->fetchAll(PDO::FETCH_ASSOC));
        } catch (\Throwable $e) {
            $cache[$table] = [];
        }
        return $cache[$table];
    }

    /**
     * @param bool $overwrite Restore the snapshot over a row that still exists
     *                        (the soft-delete case). Children stay INSERT IGNORE
     *                        so a partially-restored set is not clobbered.
     */
    private static function insertRaw(string $table, array $row, bool $overwrite = false): void
    {
        if (!$row) return;
        $cols = array_keys($row);
        $colList = implode(',', array_map(fn($c) => "`$c`", $cols));
        $ph = implode(',', array_fill(0, count($cols), '?'));
        $binds = array_values($row);

        if ($overwrite) {
            $updates = implode(',', array_map(fn($c) => "`$c` = VALUES(`$c`)", $cols));
            $sql = "INSERT INTO `$table` ($colList) VALUES ($ph) ON DUPLICATE KEY UPDATE $updates";
        } else {
            // A row already put back by an earlier restore must not abort the rest.
            $sql = "INSERT IGNORE INTO `$table` ($colList) VALUES ($ph)";
        }
        Database::pdo()->prepare($sql)->execute($binds);
    }

    private static function tableExists(string $table): bool
    {
        $st = Database::pdo()->prepare(
            "SELECT COUNT(*) FROM information_schema.TABLES
             WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ?"
        );
        $st->execute([Database::table($table)]);
        return (int)$st->fetchColumn() > 0;
    }

    /**
     * A line the admin can actually recognise in the bin.
     *
     * Plenty of tables have no name column at all — a repayment installment is
     * just numbers — and those were all landing in the bin as "(no name)". For
     * those, describe the row from what it does have, and say which parent it
     * belonged to so two identical-looking installments can be told apart.
     */
    private static function labelFor(string $table, array $row): ?string
    {
        $money = fn($v) => '₹' . number_format((float)$v, 0);

        switch ($table) {
            case 'loans':
                // Both halves matter: the number identifies the loan, the name
                // tells the admin whose it was.
                return self::join([
                    $row['loan_number']   ?? null,
                    $row['customer_name'] ?? null,
                    !empty($row['loan_amount']) ? $money($row['loan_amount']) : null,
                ]);

            case 'funds':
                return self::join([
                    $row['fund_number']   ?? null,
                    $row['customer_name'] ?? null,
                ]);

            case 'chit_groups':
                return self::join([
                    $row['group_name']   ?? null,
                    $row['group_number'] ?? null,
                ]);

            case 'repayment_schedule':
                $parts = ['Installment #' . (int)($row['installment_no'] ?? 0)];
                if (!empty($row['emi_amount'])) $parts[] = $money($row['emi_amount']);
                if (!empty($row['due_date']))   $parts[] = 'due ' . $row['due_date'];
                $loan = self::parentLabel('loans', $row['loan_id'] ?? null, ['loan_number', 'customer_name']);
                if ($loan) $parts[] = $loan;
                return self::join($parts);

            case 'chit_schedules':
                $parts = ['Draw #' . (int)($row['installment_no'] ?? 0)];
                if (!empty($row['payable_amount'])) $parts[] = $money($row['payable_amount']);
                if (!empty($row['due_date']))       $parts[] = 'due ' . $row['due_date'];
                $grp = self::parentLabel('chit_groups', $row['group_id'] ?? null, ['group_name', 'group_number']);
                if ($grp) $parts[] = $grp;
                return self::join($parts);

            case 'fund_payments':
                $parts = ['Week ' . (int)($row['week_no'] ?? 0)];
                if (!empty($row['amount'])) $parts[] = $money($row['amount']);
                if (!empty($row['customer_name'])) $parts[] = (string)$row['customer_name'];
                return self::join($parts);

            case 'chit_passbook':
                $parts = ['Passbook draw #' . (int)($row['installment_no'] ?? 0)];
                if (!empty($row['member_name']))    $parts[] = (string)$row['member_name'];
                if (!empty($row['group_name']))     $parts[] = (string)$row['group_name'];
                if (!empty($row['payable_amount'])) $parts[] = $money($row['payable_amount']);
                return self::join($parts);

            case 'chit_payments':
                $parts = [];
                $parts[] = !empty($row['installment_no'])
                    ? 'Draw #' . (int)$row['installment_no'] . ' contribution'
                    : 'Chit contribution';
                if (!empty($row['amount']))        $parts[] = $money($row['amount']);
                if (!empty($row['customer_name'])) $parts[] = (string)$row['customer_name'];
                return self::join($parts);

            case 'collections':
                $parts = [];
                if (!empty($row['receipt_number']))    $parts[] = (string)$row['receipt_number'];
                if (!empty($row['collection_amount'])) $parts[] = $money($row['collection_amount']);
                if (!empty($row['collection_date']))   $parts[] = (string)$row['collection_date'];
                return self::join($parts) ?? 'Collection';

            case 'handovers':
                $parts = ['Cash handover'];
                if (!empty($row['total_amount']))   $parts[] = $money($row['total_amount']);
                if (!empty($row['handover_date']))  $parts[] = (string)$row['handover_date'];
                return self::join($parts);

            case 'account_ledger':
                // The title alone is what the fallback would pick, and two
                // entries called "Office rent" are indistinguishable in a bin.
                // The amount and its direction are what an admin restores by.
                $type  = strtolower((string)($row['entry_type'] ?? ''));
                $isOut = str_contains($type, 'out') || $type === 'expense';
                $parts = [$row['title'] ?? 'Ledger entry'];
                if (!empty($row['amount'])) $parts[] = ($isOut ? '− ' : '+ ') . $money($row['amount']);
                if (!empty($row['category']))   $parts[] = (string)$row['category'];
                if (!empty($row['entry_date'])) $parts[] = (string)$row['entry_date'];
                return self::join($parts);

            case 'push_subscriptions':
                return 'Push notification subscription';
        }

        foreach (self::LABEL_COLUMNS as $col) {
            if (!empty($row[$col]) && is_scalar($row[$col])) {
                return mb_substr(trim((string)$row[$col]), 0, 200);
            }
        }

        // Last resort: anything readable beats "(no name)".
        foreach ($row as $k => $v) {
            if ($k === 'id' || !is_scalar($v) || $v === '' || $v === null) continue;
            if (is_string($v) && preg_match('/^[0-9a-f-]{36}$/i', $v)) continue;
            return mb_substr(trim((string)$v), 0, 120);
        }
        return null;
    }

    private static function join(array $parts): ?string
    {
        $parts = array_values(array_filter($parts, fn($p) => $p !== null && $p !== ''));
        return $parts ? mb_substr(implode(' · ', $parts), 0, 200) : null;
    }

    /** Name of the row this one hangs off, so siblings are distinguishable. */
    private static function parentLabel(string $table, $id, array $columns): ?string
    {
        if (empty($id)) return null;
        try {
            $st = Database::pdo()->prepare("SELECT * FROM `$table` WHERE `id` = ? LIMIT 1");
            $st->execute([$id]);
            $parent = $st->fetch(PDO::FETCH_ASSOC);
            if (!$parent) return null;
            foreach ($columns as $c) {
                if (!empty($parent[$c])) return mb_substr(trim((string)$parent[$c]), 0, 80);
            }
        } catch (\Throwable $e) {
            // A label is a nicety; never let it break the archive.
        }
        return null;
    }
}
