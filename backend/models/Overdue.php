<?php
// Overdue is a *derived* view, not a stored table: an account is overdue when a
// loan has one or more repayment_schedule installments whose due date has passed
// and which aren't fully paid. This model computes that live from the database
// and can reconcile each loan's status column so dashboards stay consistent.

class Overdue extends Model
{
    // Reuse the loans table for column metadata; reads use the custom query below.
    protected static string $table = 'loans';
    private static bool $schemaChecked = false;

    public static function ensureSchema(): void
    {
        if (self::$schemaChecked) return;
        self::$schemaChecked = true;
        $pdo = Database::pdo();
        try {
            $cols = $pdo->query("SHOW COLUMNS FROM `loans` LIKE 'penalty_enabled'")->fetchAll();
            if (empty($cols)) {
                $pdo->exec("ALTER TABLE `loans` ADD COLUMN `penalty_enabled` TINYINT(1) NOT NULL DEFAULT 0");
            }
            $cols = $pdo->query("SHOW COLUMNS FROM `loans` LIKE 'penalty_rate_per_day'")->fetchAll();
            if (empty($cols)) {
                $pdo->exec("ALTER TABLE `loans` ADD COLUMN `penalty_rate_per_day` DECIMAL(10,2) NOT NULL DEFAULT 0.00");
            }
            $cols = $pdo->query("SHOW COLUMNS FROM `loans` LIKE 'penalty_amount'")->fetchAll();
            if (empty($cols)) {
                $pdo->exec("ALTER TABLE `loans` ADD COLUMN `penalty_amount` DECIMAL(10,2) NOT NULL DEFAULT 0.00");
            }
            $cols = $pdo->query("SHOW COLUMNS FROM `repayment_schedule` LIKE 'penalty_amount'")->fetchAll();
            if (empty($cols)) {
                $pdo->exec("ALTER TABLE `repayment_schedule` ADD COLUMN `penalty_amount` DECIMAL(10,2) NOT NULL DEFAULT 0.00");
            }
        } catch (Throwable $e) {
            // Ignore error
        }
    }

    /**
     * Live list of overdue accounts with days-overdue and the outstanding
     * past-due amount, joined to customer contact details. Newest-overdue first.
     */
    /**
     * @param string|null $agentId When given, only the loans assigned to that
     *   agent. Overdue builds its own SQL rather than going through
     *   QueryParser, so the scope that covers rest.php does not reach it —
     *   without this the Overdue screen is a door around the rule on loans.
     */
    /**
     * The live overdue list.
     *
     * Both scopes are "whose book is this": an agent sees the loans assigned
     * to them, a customer sees their own. Passing neither returns everything,
     * which is the admin view — so a caller that forgets to scope a customer
     * hands them the whole borrower directory, which is exactly what used to
     * happen. The controller is where that is decided.
     */
    public static function accounts(?string $agentId = null, ?string $customerId = null): array
    {
        self::ensureSchema();
        $today = date('Y-m-d');
        $sql = "
            SELECT
                l.id                         AS loan_id,
                l.loan_number,
                l.customer_id,
                l.customer_name,
                l.loan_amount,
                l.loan_type,
                l.emi,
                l.outstanding_balance,
                l.penalty_amount             AS loan_penalty_amount,
                l.penalty_enabled,
                l.penalty_rate_per_day,
                l.penalty_per_week,
                l.status,
                l.agent_name,
                l.assigned_agent,
                c.mobile,
                c.address,
                COUNT(s.id)                  AS overdue_installments,
                COALESCE(SUM(s.balance), 0)  AS overdue_amount,
                COALESCE(SUM(s.penalty_amount), 0) AS accrued_penalty,
                MIN(s.due_date)              AS earliest_due_date,
                DATEDIFF(?, MIN(s.due_date)) AS days_overdue
            FROM loans l
            JOIN repayment_schedule s
                ON s.loan_id = l.id AND s.delflag = 0 AND s.due_date < ? AND s.status <> 'paid'
            LEFT JOIN customers c ON c.id = l.customer_id AND c.delflag = 0
            WHERE l.delflag = 0 AND l.status <> 'closed'
              " . ($agentId ? 'AND l.assigned_agent = ?' : '') . "
              " . ($customerId ? 'AND l.customer_id = ?' : '') . "
            GROUP BY
                l.id, l.loan_number, l.customer_id, l.customer_name, l.loan_amount,
                l.loan_type, l.emi, l.outstanding_balance, l.penalty_amount,
                l.penalty_enabled, l.penalty_rate_per_day, l.penalty_per_week, l.status, l.agent_name,
                l.assigned_agent, c.mobile, c.address
            HAVING overdue_amount > 0
            ORDER BY days_overdue DESC, overdue_amount DESC
        ";
        // Same order as the two optional clauses above.
        $binds = [$today, $today];
        if ($agentId)    $binds[] = $agentId;
        if ($customerId) $binds[] = $customerId;
        $stmt = Database::pdo()->prepare($sql);
        $stmt->execute($binds);
        $rows = $stmt->fetchAll();

        // Coerce numeric strings PDO returns into real numbers for the JSON API.
        foreach ($rows as &$r) {
            foreach (['loan_amount', 'emi', 'outstanding_balance', 'overdue_amount', 'loan_penalty_amount', 'accrued_penalty', 'penalty_rate_per_day'] as $n) {
                if (isset($r[$n])) $r[$n] = (float)$r[$n];
            }
            $r['overdue_installments'] = (int)$r['overdue_installments'];
            $r['days_overdue'] = (int)$r['days_overdue'];
            $r['penalty_enabled'] = !empty($r['penalty_enabled']);

            $isWeekly = (($r['loan_type'] ?? '') === 'weekly');
            // `penalty_enabled` and `penalty_rate_per_day` stay in the payload
            // because the screen shows a loan's terms. Nothing here applies
            // them any more — see below.
            // The penalty set on the loan wins; blank falls back to the automatic
            // 1% of principal (min ₹100) — the same rule LoanRecalc charges by.
            $manualWeekly = (float)($r['penalty_per_week'] ?? 0);
            $weeklyPenaltyPerMissed = !$isWeekly ? 0.0
                : ($manualWeekly > 0 ? round($manualWeekly, 2)
                : ($r['loan_amount'] > 0 ? max(100.0, round($r['loan_amount'] * 0.01, 2)) : 0.0));

            // What is owed in fees is the figure LoanRecalc wrote, not a sum
            // worked out again here.
            //
            // This used to be `overdue_installments * the weekly rate`, which
            // is a different and worse answer three ways over. It charges an
            // instalment whose grace has not run out — a weekly one due on the
            // 11th is not a missed week until the 18th. It ignores fees the
            // borrower has already paid, which are credited against the
            // charges as they accrue. And it cannot see a fee that outlived
            // the instalment it was charged for, because that row is no longer
            // overdue. The screen showed one number and the schedule beside it
            // showed another.
            //
            // The loan carries the total; the joined rows are the fallback for
            // a loan whose figure has not been written yet. The same order
            // `dueSheetFor` uses, so the route and this screen agree.
            $penalty = (float)($r['loan_penalty_amount'] ?? 0.0);
            if ($penalty <= 0) $penalty = (float)($r['accrued_penalty'] ?? 0.0);

            $r['penalty_amount'] = (float)$penalty;
            $r['weekly_penalty_rate'] = (float)$weeklyPenaltyPerMissed;
            $r['total_due_with_penalty'] = round($r['overdue_amount'] + $penalty, 2);
        }
        return $rows;
    }

    /**
     * Reconcile loans.status against the schedule so time-based overdues are
     * reflected without waiting for a payment event:
     *   active → overdue  when a past-due unpaid installment exists,
     *   overdue → active  when none remain (and the loan isn't closed).
     *
     * Then, once a calendar day, bring the figures themselves up to date —
     * see accrueForToday(). Returns the number of loans this moved, by status
     * or by figures, which is what the dashboards use to decide whether the
     * loan list they are holding needs asking for again.
     */
    public static function recompute(?string $customerId = null): int
    {
        self::ensureSchema();
        $today = date('Y-m-d');
        $pdo = Database::pdo();

        // Scoped to one borrower's book when a customer asks for it. They may
        // reconcile what they can already see and nothing else, and it is a
        // loan or three rather than the whole business.
        $mine    = $customerId ? ' AND l.customer_id = ?' : '';
        $andMine = fn(array $args) => $customerId ? array_merge($args, [$customerId]) : $args;

        // Instalment rows first. Their status is derived from the due date,
        // but nothing re-derives it as time passes: LoanRecalc only runs when
        // a loan or a collection is written, so a row whose date slipped by
        // last week still reads "Pending". That is why a daily loan could show
        // seven past-due instalments and an Overdue count of zero.
        //
        // Only 'pending' moves — a partly paid row stays 'partial' and a
        // settled one stays 'paid', matching LoanRecalc's precedence exactly.
        $pdo->prepare("
            UPDATE repayment_schedule s JOIN loans l ON l.id = s.loan_id
               SET s.status = 'overdue'
             WHERE s.delflag = 0 AND s.status = 'pending'
               AND s.due_date IS NOT NULL AND s.due_date < ? AND s.balance > 0
               $mine
        ")->execute($andMine([$today]));

        // The reverse, so a regenerated schedule with later dates settles back
        // instead of staying stuck on 'overdue'.
        $pdo->prepare("
            UPDATE repayment_schedule s JOIN loans l ON l.id = s.loan_id
               SET s.status = 'pending'
             WHERE s.delflag = 0 AND s.status = 'overdue'
               AND (s.due_date IS NULL OR s.due_date >= ?) AND s.balance > 0
               $mine
        ")->execute($andMine([$today]));

        $toOverdue = $pdo->prepare("
            UPDATE loans l SET l.status = 'overdue'
            WHERE l.delflag = 0 AND l.status = 'active'
              AND EXISTS (
                SELECT 1 FROM repayment_schedule s
                WHERE s.loan_id = l.id AND s.delflag = 0 AND s.due_date < ? AND s.status <> 'paid'
              )
              $mine
        ");
        $toOverdue->execute($andMine([$today]));
        $changed = $toOverdue->rowCount();

        $toActive = $pdo->prepare("
            UPDATE loans l SET l.status = 'active'
            WHERE l.delflag = 0 AND l.status = 'overdue'
              AND NOT EXISTS (
                SELECT 1 FROM repayment_schedule s
                WHERE s.loan_id = l.id AND s.delflag = 0 AND s.due_date < ? AND s.status <> 'paid'
              )
              $mine
        ");
        $toActive->execute($andMine([$today]));
        $changed += $toActive->rowCount();

        return $changed + self::accrueForToday($today, $customerId);
    }

    /**
     * Bring the date-dependent figures up to date, once a calendar day.
     *
     * recompute() above moves status words. The numbers those words stand for
     * — the fee on a missed instalment, the balance it is charged against —
     * are LoanRecalc's, and LoanRecalc runs only when a loan or a collection
     * is written, or when a single loan's schedule is opened by id. Nothing
     * re-derives them as time passes, so a loan nobody opens and nobody pays
     * keeps the figures it had the last time somebody did. The agent route is
     * built from exactly those figures: it could show eleven missed weeks and
     * not a rupee of fee against them, because no fee had ever been computed
     * for weeks that went by while the loan sat untouched.
     *
     * Every one of those figures is a function of today's date, so it moves at
     * most once a day — which is the whole reason this is affordable. The day
     * is claimed with one conditional UPDATE before any work starts, so two
     * workers arriving in the same second do it once between them. Claiming
     * first means a crash mid-run skips the rest of that day's loans rather
     * than letting every worker retry the lot; the loans missed are picked up
     * by the next write or schedule open, and by tomorrow's run.
     *
     * Only loans that are behind are touched. A loan with nothing past due has
     * no date-dependent figure to move, and LoanRecalc is not free.
     *
     * Returns how many loans were recalculated, so the caller's "did anything
     * move" count covers a day where only the figures changed.
     */
    private static function accrueForToday(string $today, ?string $customerId = null): int
    {
        $pdo = Database::pdo();
        // One borrower's book claims its own day. A customer reconciling their
        // three loans must not claim the day for the whole business, or the
        // other hundred would wait until tomorrow; and the whole business
        // claiming the day must not stop them, which it does not, because
        // LoanRecalc is idempotent and theirs would already be right.
        $key = $customerId ? 'accrual_cust_' . $customerId : 'accrual_day';

        try {
            // Seed-then-claim. The seed is a no-op after the first ever call;
            // the claim succeeds for exactly one caller per calendar day.
            $pdo->prepare("INSERT IGNORE INTO `app_state` (`k`, `v`) VALUES (?, '')")
                ->execute([$key]);
            $claim = $pdo->prepare(
                "UPDATE `app_state` SET `v` = ?, `updated_at` = NOW()
                  WHERE `k` = ? AND `v` < ?"
            );
            $claim->execute([$today, $key, $today]);
            if ($claim->rowCount() === 0) return 0;
        } catch (\Throwable $e) {
            // Without the marker there is no safe way to rate-limit this, and
            // running it on every request would be worse than running it late.
            error_log('Overdue accrual claim failed: ' . $e->getMessage());
            return 0;
        }

        try {
            $ids = $pdo->prepare(
                "SELECT DISTINCT l.id
                   FROM loans l
                   JOIN repayment_schedule s
                     ON s.loan_id = l.id AND s.delflag = 0
                        AND s.due_date IS NOT NULL AND s.due_date < ?
                        AND s.status <> 'paid' AND s.balance > 0
                  WHERE l.delflag = 0 AND l.status IN ('active', 'overdue')"
                . ($customerId ? ' AND l.customer_id = ?' : '')
            );
            $ids->execute($customerId ? [$today, $customerId] : [$today]);
            $loanIds = $ids->fetchAll(PDO::FETCH_COLUMN, 0) ?: [];
            if (!$loanIds) return 0;

            LoanRecalc::syncMany($loanIds);
            error_log('Overdue accrual: recalculated ' . count($loanIds) . ' loan(s) for ' . $today
                      . ($customerId ? ' (customer ' . $customerId . ')' : ''));
            return count($loanIds);
        } catch (\Throwable $e) {
            error_log('Overdue accrual failed: ' . $e->getMessage());
            return 0;
        }
    }
}
