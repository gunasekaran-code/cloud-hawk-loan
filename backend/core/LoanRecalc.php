<?php
/**
 * Authoritative loan recalculation — the single source of truth for a loan's
 * live figures (repayment schedule, outstanding balance, monthly interest).
 *
 * This used to run only in the browser (frontend/src/schedule.ts), so a
 * collection recorded from anywhere else — the agent app, a direct API call, an
 * import, a second tab — left the loan card showing stale numbers. Running it
 * here, inside the request that writes the payment, makes the database itself
 * correct so every client reads live data.
 *
 * Idempotent: it always recomputes from the current set of collections, so it
 * stays right after a payment is edited or deleted.
 */
class LoanRecalc
{
    /** Recompute every loan touched by a set of loan ids. */
    public static function syncMany(array $loanIds): void
    {
        $loanIds = array_unique(array_filter($loanIds));
        foreach ($loanIds as $id) {
            try {
                self::sync((string)$id);
            } catch (\Throwable $e) {
                // A recalc failure must never fail the payment that triggered it.
                error_log('LoanRecalc failed for loan ' . $id . ': ' . $e->getMessage());
            }
        }

        // A payment can close a loan or push it overdue, which changes what
        // the customer directory should show next to that customer.
        if ($loanIds) {
            Customer::recalcLoanStatus(Customer::idsForLoans(array_values($loanIds)));
        }
    }

    public static function sync(string $loanId): void
    {
        if ($loanId === '') return;
        $pdo = Database::pdo();

        $stmt = $pdo->prepare('SELECT * FROM `loans` WHERE `id` = ? LIMIT 1');
        $stmt->execute([$loanId]);
        $loan = $stmt->fetch();
        if (!$loan) return;

        $loan = self::backfillTotals($pdo, $loan);

        $stmt = $pdo->prepare(
            'SELECT `collection_amount`, `penalty_amount`, `notes`, `collection_date`
               FROM `collections` WHERE `loan_id` = ? AND `delflag` = 0
              ORDER BY `collection_date` ASC, `created_at` ASC'
        );
        $stmt->execute([$loanId]);
        $collections = $stmt->fetchAll();

        $stmt = $pdo->prepare(
            // delflag = 0 matters here: the schedule screen reads through
            // rest.php, which hides deleted rows, so summing them here made
            // the Total Due tile disagree with the instalments listed below it.
            'SELECT * FROM `repayment_schedule` WHERE `loan_id` = ? AND `delflag` = 0 ORDER BY `installment_no` ASC'
        );
        $stmt->execute([$loanId]);
        $rows = $stmt->fetchAll();

        if (($loan['loan_type'] ?? '') === 'monthly_interest') {
            self::syncMonthlyInterest($pdo, $loan, $collections, $rows);
        } else {
            self::syncRegular($pdo, $loan, $collections, $rows);
        }
    }

    /**
     * The part of a receipt that pays down the loan.
     *
     * A receipt can carry a late fee as well as an instalment. The fee is not
     * a repayment — it is charged *because* a repayment was late — so it must
     * not come off the balance. Collecting ₹1,400 against a ₹1,300 instalment
     * carrying a ₹100 penalty used to take a ₹13,000 loan down to ₹11,600,
     * which credited the customer with her own fine and recorded no penalty
     * income anywhere.
     *
     * The split is recorded on the receipt rather than guessed at here, so the
     * book can always say which rupees were which.
     */
    private static function loanPortion(array $c): float
    {
        $amount  = (float)($c['collection_amount'] ?? 0);
        $penalty = max(0.0, (float)($c['penalty_amount'] ?? 0));
        // Clamped: a receipt can never be more penalty than it is money.
        return self::round2(max(0.0, $amount - min($penalty, $amount)));
    }

    /** The late fee inside a receipt, never more than the receipt itself. */
    private static function penaltyPortion(array $c): float
    {
        $amount  = (float)($c['collection_amount'] ?? 0);
        $penalty = max(0.0, (float)($c['penalty_amount'] ?? 0));
        return self::round2(min($penalty, max(0.0, $amount)));
    }

    /**
     * The receipts, in the order they arrived, each still carrying its date.
     *
     * `$amountOf` picks the part of a receipt that takes part in whatever is
     * being allocated — the repayment portion for the schedule cascade, since
     * a late fee rides on the same receipt and is not a repayment. A receipt
     * contributing nothing is left out: a fee-only payment settled no
     * instalment and must not end up dated against one.
     */
    /**
     * The day each instalment's late fee is charged: the day after it falls due.
     *
     * The rule the business works to: a weekly instalment due Sat 18 Oct that
     * is not paid that day is charged the loan's penalty on Sun 19 Oct — once.
     * Nothing more is added for the rest of that week; the next instalment
     * (due 25 Oct) is charged on 26 Oct only if it, too, goes unpaid.
     *
     * This used to be the NEXT instalment's due date — a full cycle of grace,
     * so a missed weekly instalment was not charged until a week later. That
     * is not how the office charges, and customers saw no fee on the day they
     * expected one.
     *
     * Paying on the due date itself is on time: `paid_date < grace` below.
     * Returned by position, matching $rows. `$loanType` is unused now that the
     * date no longer depends on the cycle; kept so callers need not change.
     */
    private static function graceDates(array $rows, string $loanType): array
    {
        $out = [];
        foreach ($rows as $r) {
            $due = (string)($r['due_date'] ?? '');
            $out[] = $due === '' ? null : date('Y-m-d', strtotime($due . ' +1 day'));
        }
        return $out;
    }

    private static function datedPool(array $collections, callable $amountOf): array
    {
        $pool = [];
        foreach ($collections as $c) {
            $amt = self::round2((float)$amountOf($c));
            if ($amt <= 0) continue;
            $pool[] = [
                'amt'  => $amt,
                'date' => substr((string)($c['collection_date'] ?? ''), 0, 10),
            ];
        }
        return $pool;
    }

    /**
     * Draw $want from the front of a dated pool, and say which receipt the
     * last of it came from.
     *
     * The pool and its cursor are carried across the whole walk, so the
     * receipts are consumed in the order they arrived — the same order the
     * money is cascaded in. That is what makes "this instalment was settled
     * on this date" an answer rather than a guess: it is the date of the
     * receipt whose money finished the row, which is the day the customer
     * actually cleared it.
     *
     * Returns null for a row nothing reached. An instalment nobody has paid
     * has no date, which is a different fact from paying zero on its due day.
     */
    private static function drawFrom(array &$pool, int &$cursor, float $want): ?string
    {
        $date = null;
        $n = count($pool);
        // Half a paisa: below that there is nothing left to allocate, and
        // chasing it would spin on floating-point dust.
        while ($want > 0.005 && $cursor < $n) {
            $have = (float)$pool[$cursor]['amt'];
            if ($have <= 0.005) { $cursor++; continue; }
            $take = min($want, $have);
            $want -= $take;
            $pool[$cursor]['amt'] = self::round2($have - $take);
            if ($pool[$cursor]['date'] !== '') $date = $pool[$cursor]['date'];
            if ((float)$pool[$cursor]['amt'] <= 0.005) $cursor++;
        }
        return $date;
    }

    private static function round2(float $n): float
    {
        return round($n, 2);
    }

    /**
     * Split one payment into principal / interest using the note the collector
     * chose in the UI ("Principal Part-Payment", "Monthly Interest Payment").
     * Unlabelled payments settle the current month's interest first and only
     * then bite into principal.
     */
    private static function classify(string $notes): string
    {
        $n = mb_strtolower($notes);
        // "[Full Closure]" is written by the Full Balance button, and closing
        // a loan is a settlement of its principal — but the phrase contains
        // neither "principal" nor அசல், so it used to fall through to the
        // untagged branch and pay the month's interest first. The button
        // promised to close the loan and left it open owing a month.
        if (str_contains($n, 'principal')
            || str_contains($n, "\u{0B85}\u{0B9A}\u{0BB2}\u{0BCD}")
            || str_contains($n, 'part-payment')
            || str_contains($n, 'full closure')
            || str_contains($n, 'closure')
        ) {
            return 'principal';
        }
        if (str_contains($n, 'interest') || str_contains($n, "\u{0BB5}\u{0B9F}\u{0BCD}\u{0B9F}\u{0BBF}")) {
            return 'interest';
        }
        return 'general';
    }

    /**
     * BRANCH A — Monthly interest loans (maatha vatti / மாத வட்டி).
     * Principal repayment is flexible; the monthly interest is always
     * recalculated against whatever principal is still outstanding, so paying
     * down principal immediately lowers the monthly due.
     */
    private static function syncMonthlyInterest(PDO $pdo, array $loan, array $collections, array $rows): void
    {
        $ratePct = (float)($loan['interest_percentage'] ?? 0);
        $remainingPrincipal = (float)($loan['loan_amount'] ?? 0);
        $availableInterestPaid = 0.0;
        // What went to interest, receipt by receipt, so the instalments below
        // can be dated the same way the regular cascade dates its own. The
        // amounts here are decided entirely by the branches below; this only
        // remembers which receipt each contribution came from.
        $interestDates = [];
        $note = function (float $amt, array $c) use (&$interestDates) {
            $amt = self::round2($amt);
            if ($amt <= 0) return;
            $interestDates[] = [
                'amt'  => $amt,
                'date' => substr((string)($c['collection_date'] ?? ''), 0, 10),
            ];
        };

        foreach ($collections as $c) {
            // A late fee is neither interest nor principal, so it takes no part
            // in this allocation either.
            $amt = self::loanPortion($c);
            if ($amt <= 0) continue;

            switch (self::classify((string)($c['notes'] ?? ''))) {
                case 'principal':
                    $pPay = min($remainingPrincipal, $amt);
                    $remainingPrincipal = max(0.0, $remainingPrincipal - $pPay);
                    $availableInterestPaid += ($amt - $pPay);
                    $note($amt - $pPay, $c);
                    break;

                case 'interest':
                    $availableInterestPaid += $amt;
                    $note($amt, $c);
                    break;

                default:
                    // Untagged: the month's interest, or money against the
                    // principal — decided by the size of it, because the size
                    // is the only thing the receipt actually says.
                    //
                    // It used to take the month's interest off the top of
                    // every payment and send the rest to the principal, which
                    // is the one split nobody ever means. Handing over the
                    // whole ₹60,000 outstanding left ₹3,600 owing and the loan
                    // open; handing over ₹30,000 of a ₹60,000 principal left
                    // ₹33,600 rather than ₹30,000, and the month's interest
                    // went from ₹1,800 to ₹2,016.
                    //
                    // On this plan the monthly payment IS the month's
                    // interest. Anything larger than that is somebody paying
                    // down what they owe, and is treated as such.
                    $curMonthlyInterest = self::round2($remainingPrincipal * ($ratePct / 100));
                    if ($amt <= $curMonthlyInterest) {
                        $availableInterestPaid += $amt;
                        $note($amt, $c);
                    } else {
                        $pPay = min($remainingPrincipal, $amt);
                        $remainingPrincipal = max(0.0, $remainingPrincipal - $pPay);
                        // Anything over the principal itself is interest; a
                        // borrower cannot repay more principal than she has.
                        $availableInterestPaid += ($amt - $pPay);
                        $note($amt - $pPay, $c);
                    }
                    break;
            }
        }

        $remainingPrincipal = self::round2($remainingPrincipal);
        $newMonthlyInterest = $remainingPrincipal > 0
            ? self::round2($remainingPrincipal * ($ratePct / 100))
            : 0.0;

        // Grow the months before allocating, or the last of them has nowhere
        // to land. $rows comes back with whatever was added.
        $rows = self::ensureInterestMonths(
            $pdo, $loan, $rows, $remainingPrincipal, $availableInterestPaid, $newMonthlyInterest
        );

        self::writeInterestSchedule($pdo, $rows, $remainingPrincipal, $newMonthlyInterest,
                                   $availableInterestPaid, $interestDates);

        // For this loan type the real debt is the remaining principal, and the
        // emi column carries the *current* monthly interest.
        self::writeLoan($pdo, $loan, $remainingPrincipal, $newMonthlyInterest);
        self::writeInterestPlanTotals($pdo, $loan);
    }

    /**
     * Put the plan's own totals on the loan.
     *
     * Maatha vatti repays the principal and holds one month's interest
     * back at disbursement, so `total_repayment` is the principal and
     * `total_interest` is that month. Loans written while this was
     * modelled as interest-on-top carry principal + a term's worth
     * instead, which makes the Account Book book ₹60,000 leaving the safe
     * on a loan that handed over ₹56,400, and asks the borrower to repay
     * ₹63,600 for ₹56,400 of cash.
     *
     * Written here rather than migrated, so a loan corrects itself the
     * next time anything touches it — a payment, an edit, opening its
     * schedule — the same way every other derived figure on it does.
     * Idempotent: both sides are functions of principal and rate.
     *
     * A closed loan is left alone. Its totals are history: settling early
     * rewrites `total_interest` to the interest actually earned, and
     * re-deriving the original terms over the top would undo that.
     */
    private static function writeInterestPlanTotals(PDO $pdo, array $loan): void
    {
        if (($loan['status'] ?? '') === 'closed') return;

        $principal = (float)($loan['loan_amount'] ?? 0);
        if ($principal <= 0) return;
        $monthly = self::round2($principal * ((float)($loan['interest_percentage'] ?? 0)) / 100);

        if (abs((float)($loan['total_repayment'] ?? 0) - $principal) < 0.01
            && abs((float)($loan['total_interest'] ?? 0) - $monthly) < 0.01) {
            return;
        }
        $pdo->prepare('UPDATE `loans` SET `total_repayment` = ?, `total_interest` = ? WHERE `id` = ?')
            ->execute([$principal, $monthly, $loan['id']]);
    }

    /**
     * Give a maatha vatti loan as many months as it has actually run.
     *
     * The plan has no term. `loan_duration` is a number somebody typed into
     * the Create Loan form — FV067 says one month — and the schedule was
     * built to exactly that length, so the rows ran out while the loan kept
     * running. FV067 took two months of interest against its single
     * instalment: the first settled it and the second landed on nothing at
     * all. Real money, recorded as a receipt, reflected nowhere on the loan.
     *
     * A row is owed for every month that has come round since the loan
     * started, plus the one now running, and never fewer than the interest
     * already paid can fill. Rows are only ever appended — a month that has
     * been and gone is history, and the paid ones keep their dates.
     *
     * Stops once the principal is cleared: a settled loan accrues nothing
     * more, so it needs no further months. Capped, so a start date that is
     * wrong by a decade cannot write ten thousand rows.
     *
     * Returns the schedule, including whatever was added.
     */
    private static function ensureInterestMonths(
        PDO $pdo,
        array $loan,
        array $rows,
        float $principal,
        float $interestPaid,
        float $monthly
    ): array {
        if ($principal <= 0.01 || $monthly <= 0) return $rows;

        $start = substr((string)($loan['start_date'] ?? ''), 0, 10);
        if ($start === '' || strtotime($start) === false) return $rows;

        // Months between the start and today, counted on the calendar rather
        // than in days, so a 31-day month and a 28-day one both count as one.
        $s = new DateTime($start);
        $n = new DateTime(date('Y-m-d'));
        $elapsed = ((int)$n->format('Y') - (int)$s->format('Y')) * 12
                 + ((int)$n->format('n') - (int)$s->format('n'));

        $needed = max(count($rows), $elapsed + 1);
        // And enough to hold what has been paid, for a borrower who has paid
        // ahead of the calendar.
        if ($interestPaid > 0) {
            $needed = max($needed, (int)ceil($interestPaid / $monthly - 0.0001));
        }

        // Thirty years. Beyond that the start date is wrong, not the loan.
        $CAP = 360;
        if ($needed > $CAP) {
            error_log('LoanRecalc: monthly-interest loan ' . ($loan['loan_number'] ?? $loan['id'])
                      . " wants $needed months; capped at $CAP");
            $needed = $CAP;
        }
        if ($needed <= count($rows)) return $rows;

        $ins = $pdo->prepare(
            'INSERT INTO `repayment_schedule`
                 (`id`, `loan_id`, `installment_no`, `due_date`, `emi_amount`,
                  `paid_amount`, `balance`, `status`)
             VALUES (?,?,?,?,?,?,?,?)'
        );
        for ($i = count($rows) + 1; $i <= $needed; $i++) {
            // The same spacing the schedule was built with: start + i months.
            $due = (new DateTime($start))->modify("+$i months")->format('Y-m-d');
            $ins->execute([uuid4(), $loan['id'], $i, $due, $monthly, 0, $monthly, 'pending']);
        }

        $sel = $pdo->prepare(
            'SELECT * FROM `repayment_schedule` WHERE `loan_id` = ? AND `delflag` = 0
              ORDER BY `installment_no` ASC'
        );
        $sel->execute([$loan['id']]);
        return $sel->fetchAll();
    }

    private static function writeInterestSchedule(
        PDO $pdo,
        array $rows,
        float $remainingPrincipal,
        float $newMonthlyInterest,
        float $interestPool,
        array $interestDates = []
    ): void {
        if (!$rows) return;
        $today = date('Y-m-d');
        // Drawn from in step with $interestPool below — it decides nothing,
        // it only remembers which receipt each instalment's money came from.
        $cursor = 0;

        foreach ($rows as $r) {
            $oldEmi = (float)($r['emi_amount'] ?? 0);
            $targetEmi = $newMonthlyInterest;
            $paid = 0.0;
            $balance = 0.0;
            $status = 'pending';

            if ($oldEmi > 0 && $interestPool >= $oldEmi) {
                // Historical instalment already settled — keep it as billed.
                $paid = $oldEmi;
                $targetEmi = $oldEmi;
                $status = 'paid';
                $interestPool -= $oldEmi;
            } elseif ($interestPool > 0) {
                $paid = $interestPool;
                $balance = max(0.0, self::round2($newMonthlyInterest - $paid));
                $status = 'partial';
                $interestPool = 0.0;
            } elseif ($remainingPrincipal <= 0.01) {
                // Principal is cleared, so no further interest can accrue.
                $targetEmi = 0.0;
                $status = 'paid';
            } else {
                $balance = $newMonthlyInterest;
                $status = (!empty($r['due_date']) && $r['due_date'] < $today) ? 'overdue' : 'pending';
            }

            $paid = self::round2($paid);
            $targetEmi = self::round2($targetEmi);
            $balance = self::round2($balance);
            $paidDate = self::drawFrom($interestDates, $cursor, $paid);

            if ((float)$r['emi_amount'] !== $targetEmi
                || (float)$r['paid_amount'] !== $paid
                || (float)$r['balance'] !== $balance
                || $r['status'] !== $status
                || ($r['paid_date'] ?? null) !== $paidDate
            ) {
                $pdo->prepare(
                    'UPDATE `repayment_schedule`
                        SET `emi_amount` = ?, `paid_amount` = ?, `paid_date` = ?,
                            `balance` = ?, `status` = ?
                      WHERE `id` = ?'
                )->execute([$targetEmi, $paid, $paidDate, $balance, $status, $r['id']]);
            }
        }
    }

    /**
     * BRANCH B — Monthly EMI, weekly and daily loans.
     * Total collected cascades over the instalments oldest-first.
     * Automatic weekly penalty (₹100 per ₹10,000 loan per missed week) is computed for overdue weekly installments.
     */
    private static function syncRegular(PDO $pdo, array $loan, array $collections, array $rows): void
    {
        // Only the repayment part of each receipt cascades over the schedule;
        // the late fee rides along on the same receipt but is not a repayment.
        $totalCollected = 0.0;
        $penaltyCredit = 0.0;
        foreach ($collections as $c) {
            $totalCollected += self::loanPortion($c);
            $penaltyCredit += self::penaltyPortion($c);
        }
        $penaltyCredit = self::round2($penaltyCredit);

        $isWeekly = (($loan['loan_type'] ?? '') === 'weekly');
        $penaltyEnabled = !empty($loan['penalty_enabled']);
        $penaltyRatePerDay = (float)($loan['penalty_rate_per_day'] ?? 0);
        $loanAmount = (float)($loan['loan_amount'] ?? 0);

        // Weekly penalty per missed week. A manually entered penalty_per_week wins;
        // 0 falls back to the original automatic rate (1% of principal, min ₹100)
        // so loans created before the column existed are unaffected.
        $manualWeekly = (float)($loan['penalty_per_week'] ?? 0);
        $weeklyPenaltyPerMissed = 0.0;
        if ($isWeekly) {
            $weeklyPenaltyPerMissed = $manualWeekly > 0
                ? self::round2($manualWeekly)
                : ($loanAmount > 0 ? max(100.0, self::round2($loanAmount * 0.01)) : 0.0);
        }

        // Without a generated schedule there is nothing to cascade over, but the
        // loan balance must still track payments.
        if (!$rows) {
            $totalDue = (float)($loan['total_repayment'] ?? 0);
            if ($totalDue <= 0) $totalDue = (float)($loan['loan_amount'] ?? 0);
            self::writeLoan($pdo, $loan, max(0.0, self::round2($totalDue - $totalCollected)), null, 0.0);
            return;
        }

        $today = date('Y-m-d');
        $remaining = $totalCollected;
        $totalBalance = 0.0;
        $totalPenalty = 0.0;

        // The same receipts the total above was summed from, still dated and
        // still in order. Drawn from in step with the cascade below, so it
        // never decides an amount — only which receipt that amount came from.
        $pool = self::datedPool($collections, fn($c) => self::loanPortion($c));
        $cursor = 0;

        // The day each instalment's fee is charged if it is still unpaid: the
        // day after its due date (see graceDates). For a weekly loan that is
        // one flat charge per missed instalment — due 18 Oct, charged 19 Oct,
        // nothing more that week; due 25 Oct, charged 26 Oct.
        $graceUntil = self::graceDates($rows, (string)($loan['loan_type'] ?? ''));

        foreach ($rows as $idx => $r) {
            $emi = (float)($r['emi_amount'] ?? 0);
            $paid = min($remaining, $emi);
            $remaining = max(0.0, $remaining - $paid);
            $balance = self::round2($emi - $paid);
            // When this row was last moved: the receipt that finished it, or
            // the most recent one against it if it is only part paid.
            $paidDate = self::drawFrom($pool, $cursor, $paid);

            // What this instalment has already been charged. Read back rather
            // than recomputed, because a fee once incurred is not re-decided.
            $charged = self::round2((float)($r['penalty_amount'] ?? 0));

            // Has this instalment's grace run out yet?
            $grace = $graceUntil[$idx] ?? null;
            $graceOver = $grace !== null && $grace <= $today;

            // Was it still unpaid when it ran out? For an open instalment that
            // is simply true. For a settled one the answer is in `paid_date`,
            // which is why it is worth having: an instalment cleared inside
            // its own grace was never missed, and must not keep a fee charged
            // against it by the old rule.
            $stillOpen = ($paid < $emi);
            $missed = $stillOpen
                || ($paidDate !== null && $grace !== null && $paidDate >= $grace);

            if ($graceOver && $missed) {
                $accrue = 0.0;
                if ($isWeekly) {
                    $accrue = $weeklyPenaltyPerMissed;
                } elseif ($penaltyEnabled && $penaltyRatePerDay > 0) {
                    // Counted from the day the fee starts, not from the due
                    // date — otherwise a month of grace would be billed in one
                    // lump the moment it expired. And it stops on the day the
                    // instalment was paid: a settled row does not go on
                    // accruing for ever.
                    $until = $stillOpen ? $today : ($paidDate ?? $today);
                    $days = max(0, (int)((strtotime($until) - strtotime((string)$grace)) / 86400));
                    $accrue = self::round2($days * $penaltyRatePerDay);
                }
                // The per-day charge grows while the instalment stays late, so
                // take whichever is larger. The weekly one is a flat charge per
                // missed instalment and this leaves it unchanged.
                //
                // A fee charged for a week that WAS missed does not vanish
                // because the instalment has since been paid — a payment that
                // was missed does not become un-missed by arriving late. That
                // is why `$missed` above looks at when it was paid rather than
                // at whether it is still open.
                $penalty = max($accrue, $charged);
            } else {
                // Either nothing is due yet, or the grace is still running, or
                // it was cleared before the grace ran out. None of those is a
                // missed payment, so there is nothing to charge — and nothing
                // to keep, which is what takes back the fees the old rule
                // charged a cycle too early.
                $penalty = 0.0;
            }

            if ($penalty > 0) {
                // Fees already paid are spent against the fees as they accrue,
                // oldest instalment first — the same shape as the cascade
                // above, and for the same reason. Without it the figure was
                // re-derived from the overdue rows on every sync and a paid
                // penalty was simply charged again tomorrow.
                //
                // Applied to every charged row now, not only the ones still
                // late: a fee that outlives its instalment has to be clearable,
                // and paying it is the only thing that should clear it.
                //
                // Both the row and the loan total carry the remainder, because
                // the screens read whichever is to hand: the schedule sums the
                // rows, and `dueToday` prefers the loan and falls back to them.
                // Reducing only one would make the two disagree.
                $credit = min($penaltyCredit, $penalty);
                $penaltyCredit = self::round2($penaltyCredit - $credit);
                $penalty = self::round2($penalty - $credit);
                $totalPenalty += $penalty;
            }

            if ($emi > 0 && $paid >= $emi) {
                $status = 'paid';
            } elseif ($paid > 0) {
                $status = 'partial';
            } elseif (!empty($r['due_date']) && $r['due_date'] < $today) {
                $status = 'overdue';
            } else {
                $status = 'pending';
            }

            $paid = self::round2($paid);
            $totalBalance = self::round2($totalBalance + $balance);

            if ((float)$r['paid_amount'] !== $paid
                || (float)$r['balance'] !== $balance
                || (float)($r['penalty_amount'] ?? 0) !== $penalty
                || $r['status'] !== $status
                || ($r['paid_date'] ?? null) !== $paidDate
            ) {
                $pdo->prepare(
                    'UPDATE `repayment_schedule`
                        SET `paid_amount` = ?, `paid_date` = ?, `balance` = ?,
                            `penalty_amount` = ?, `status` = ?
                      WHERE `id` = ?'
                )->execute([$paid, $paidDate, $balance, $penalty, $status, $r['id']]);
            }
        }

        // outstanding_balance is what is still owed ON THE LOAN — it must never
        // include the penalty. Folding penalty in made "Remaining Loan Balance"
        // climb past the total repayment (a ₹1,30,000 loan reading ₹2,32,860), and
        // it is a figure that should only ever fall as the borrower pays.
        // The penalty is kept in penalty_amount and shown beside it as
        // "Total Due + Penalty".
        $finalOutstanding = self::round2($totalBalance);

        // Safety net: the balance cannot exceed what the loan was ever worth.
        // If it does, the schedule itself is wrong (historically, duplicated
        // rows from repeated regeneration) — clamp so the books stay sane and
        // leave a trace to find the cause.
        $ceiling = (float)($loan['total_repayment'] ?? 0);
        if ($ceiling <= 0) $ceiling = (float)($loan['loan_amount'] ?? 0);
        if ($ceiling > 0 && $finalOutstanding > $ceiling + 0.01) {
            error_log(sprintf(
                'LoanRecalc: loan %s balance %.2f exceeds total repayment %.2f (%d schedule rows) - clamping',
                $loan['loan_number'] ?? $loan['id'], $finalOutstanding, $ceiling, count($rows)
            ));
            $finalOutstanding = self::round2($ceiling);
        }

        self::writeLoan($pdo, $loan, $finalOutstanding, null, $totalPenalty);
    }

    /** Persist the loan's outstanding balance, optional emi, penalty_amount, and derived status. */
    private static function writeLoan(PDO $pdo, array $loan, float $outstanding, ?float $emi, float $penaltyAmount = 0.0): void
    {
        $set = ['`outstanding_balance` = ?', '`penalty_amount` = ?'];
        $binds = [$outstanding, $penaltyAmount];

        if ($emi !== null) {
            $set[] = '`emi` = ?';
            $binds[] = $emi;
        }

        $status = $loan['status'] ?? '';
        if ($outstanding <= 0.01 && $status !== 'closed') {
            $set[] = '`status` = ?';
            $binds[] = 'closed';
        } elseif ($outstanding > 0.01 && $status === 'closed') {
            $set[] = '`status` = ?';
            $binds[] = 'active';
        } elseif ($penaltyAmount > 0 && $status !== 'closed') {
            $set[] = '`status` = ?';
            $binds[] = 'overdue';
        } elseif ($status === 'overdue') {
            // The way back. A loan was marked overdue the moment a fee
            // appeared and never un-marked, so a borrower who cleared every
            // missed EMI and the fee still read "Overdue" everywhere. With no
            // fee owed and nothing past due unpaid, it is active again.
            $late = $pdo->prepare(
                "SELECT COUNT(*) FROM `repayment_schedule`
                  WHERE `loan_id` = ? AND COALESCE(`delflag`, 0) = 0
                    AND `status` <> 'paid' AND `due_date` IS NOT NULL AND `due_date` < ?"
            );
            $late->execute([$loan['id'], date('Y-m-d')]);
            if ((int)$late->fetchColumn() === 0) {
                $set[] = '`status` = ?';
                $binds[] = 'active';
            }
        }

        $binds[] = $loan['id'];
        $pdo->prepare('UPDATE `loans` SET ' . implode(', ', $set) . ' WHERE `id` = ?')->execute($binds);
    }

    /**
     * Heal a loan whose derived figures were never written.
     *
     * `emi`, `total_interest` and `total_repayment` used to arrive only from
     * the browser. A loan written any other way kept all three at zero, and a
     * zero `total_repayment` is actively wrong rather than merely blank: the
     * Account Book reads a disbursement as `total_repayment - total_interest`,
     * so a zero made it book the whole principal as cash out — ₹20,000 handed
     * over on a loan where the borrower took ₹18,000 and ₹2,000 was kept as
     * interest. The schedule screen showed the same zero as "Total Repayment".
     *
     * Runs on every sync, which is every loan write and every collection, so
     * an affected loan corrects itself the moment anything touches it. Only
     * non-positive fields are filled — see Loan::deriveTotals.
     */
    private static function backfillTotals(PDO $pdo, array $loan): array
    {
        // A closed loan's totals are history, not a plan, and must not be
        // re-derived from the original terms. A settled loan is the case that
        // proves it: closing early rewrites `total_interest` to the interest
        // actually earned, and a loan settled at exactly what it lent writes a
        // genuine zero there. `deriveTotals` cannot tell a real zero from a
        // missing one, so it filled the original ₹1,000 straight back in and
        // the book went on claiming interest that had been waived.
        if (strtolower(trim((string)($loan['status'] ?? ''))) === 'closed') {
            return $loan;
        }

        $fill = Loan::deriveTotals($loan);
        if (!$fill) return $loan;

        $set = [];
        $binds = [];
        foreach ($fill as $col => $val) {
            $set[] = "`$col` = ?";
            $binds[] = $val;
        }
        $binds[] = $loan['id'];
        $pdo->prepare('UPDATE `loans` SET ' . implode(', ', $set) . ' WHERE `id` = ?')->execute($binds);

        return array_merge($loan, $fill);
    }}
