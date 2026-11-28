<?php
// ============================================================
//  Each company's own payment page for its customers.
//
//  A company admin fills in their UPI ID / QR / bank account under Settings ▸
//  Payment Gateway. Their customers see exactly that on "Pay Online", pay the
//  EMI, and submit the UTR (with an optional screenshot). The admin approves
//  it under Online Payments, which records an ordinary collection against the
//  loan — so the schedule, balance and receipts update like any other payment.
//
//  Both tables live in the company's OWN database (see Tenant), so one
//  company's details and payments can never appear in another's.
// ============================================================

class Gateway
{
    private const MAX_PROOF_BYTES = 3_000_000;

    public static function ensureSchema(): void
    {
        static $done = [];
        $db = Database::scope();
        if (isset($done[$db])) return;
        $done[$db] = true;

        $pdo = Database::pdo();
        $pdo->exec("CREATE TABLE IF NOT EXISTS payment_gateway (
            `key`   VARCHAR(64) NOT NULL PRIMARY KEY,
            `value` MEDIUMTEXT  NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
        $pdo->exec("CREATE TABLE IF NOT EXISTS online_payments (
            id             CHAR(36)     NOT NULL PRIMARY KEY,
            customer_id    CHAR(36)     NULL,
            profile_id     CHAR(36)     NULL,
            customer_name  VARCHAR(191) NULL,
            loan_id        CHAR(36)     NOT NULL,
            loan_number    VARCHAR(64)  NULL,
            amount         DECIMAL(14,2) NOT NULL,
            method         VARCHAR(16)  NOT NULL DEFAULT 'upi',
            reference      VARCHAR(100) NOT NULL,
            proof          MEDIUMTEXT   NULL,
            note           TEXT         NULL,
            status         VARCHAR(16)  NOT NULL DEFAULT 'pending',
            reject_reason  TEXT         NULL,
            collection_id  CHAR(36)     NULL,
            created_at     DATETIME     NOT NULL,
            reviewed_at    DATETIME     NULL,
            reviewed_by    CHAR(36)     NULL,
            INDEX idx_online_payments_status (status),
            INDEX idx_online_payments_loan (loan_id),
            INDEX idx_online_payments_profile (profile_id)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
    }

    // -------------------------------------------------------------- settings

    public static function settings(): array
    {
        self::ensureSchema();
        $out = array_fill_keys(PaymentDetails::KEYS, '');
        foreach (Database::pdo()->query('SELECT `key`, `value` FROM payment_gateway') as $r) {
            if (array_key_exists($r['key'], $out)) $out[$r['key']] = (string)$r['value'];
        }
        return $out;
    }

    public static function saveSettings(array $b): array
    {
        self::ensureSchema();
        $v = PaymentDetails::clean($b);
        $pdo = Database::pdo();
        $pdo->beginTransaction();
        try {
            $st = $pdo->prepare('REPLACE INTO payment_gateway (`key`, `value`) VALUES (?, ?)');
            foreach ($v as $k => $val) $st->execute([$k, $val]);
            $pdo->commit();
        } catch (\Throwable $e) {
            $pdo->rollBack();
            throw $e;
        }
        return self::settings();
    }

    // -------------------------------------------------------------- customer

    /** The signed-in customer's open loans, each with what is due next. */
    public static function customerLoans(array $profile): array
    {
        $cid = $profile['customer_id'] ?? null;
        if (!$cid) return [];
        $pdo = Database::pdo();
        $st = $pdo->prepare("SELECT id, loan_number, loan_type, emi, outstanding_balance, penalty_amount, status
                               FROM loans
                              WHERE customer_id = ? AND COALESCE(delflag, 0) = 0
                                AND status IN ('active', 'overdue')
                              ORDER BY start_date");
        $st->execute([$cid]);
        $loans = $st->fetchAll();

        $next = $pdo->prepare("SELECT installment_no, due_date, emi_amount, paid_amount
                                 FROM repayment_schedule
                                WHERE loan_id = ? AND COALESCE(delflag, 0) = 0 AND status <> 'paid'
                                ORDER BY installment_no LIMIT 1");
        // What is already overdue, from the same calculation the Overdue screen
        // uses — every missed instalment plus the late fee — so a customer two
        // EMIs behind is asked for both and the fee, not just the oldest EMI.
        $overdue = [];
        foreach (Overdue::accounts(null, $cid) as $o) {
            $overdue[$o['loan_id']] = $o;
        }

        // Same "overdue" test as Overdue::accounts (due before today, not paid).
        $today = date('Y-m-d');
        $inst = $pdo->prepare("SELECT installment_no, MIN(due_date) AS due_date,
                                      MAX(emi_amount) AS emi_amount, MAX(paid_amount) AS paid_amount,
                                      MAX(penalty_amount) AS penalty_amount
                                 FROM repayment_schedule
                                WHERE loan_id = ? AND COALESCE(delflag, 0) = 0
                                  AND status <> 'paid' AND due_date IS NOT NULL AND due_date < ?
                                GROUP BY installment_no
                               HAVING MAX(emi_amount) - MAX(paid_amount) > 0
                                ORDER BY installment_no");

        foreach ($loans as &$l) {
            $next->execute([$l['id']]);
            $n = $next->fetch() ?: null;
            $l['outstanding_balance'] = (float)$l['outstanding_balance'];
            $l['penalty_amount'] = (float)$l['penalty_amount'];
            $l['emi'] = (float)$l['emi'];
            $l['next_due'] = $n ? [
                'installment_no' => (int)$n['installment_no'],
                'due_date'       => $n['due_date'],
                'amount'         => max(0, round((float)$n['emi_amount'] - (float)$n['paid_amount'], 2)),
            ] : null;

            $o = $overdue[$l['id']] ?? null;
            $l['overdue'] = $o ? [
                'installments' => (int)$o['overdue_installments'],
                'since'        => $o['earliest_due_date'],
                'days'         => (int)$o['days_overdue'],
                'emi_amount'   => round((float)$o['overdue_amount'], 2),
                'penalty'      => round((float)$o['penalty_amount'], 2),
                'total'        => round((float)$o['total_due_with_penalty'], 2),
            ] : null;

            // Which instalments this payment covers, one line each: every
            // overdue one, or the next one when nothing is overdue. The
            // schedule can hold a duplicate row for an instalment after a
            // rebuild, so it is read per instalment number.
            $inst->execute([$l['id'], $today]);
            $rows = $inst->fetchAll();
            if (!$rows && $n) {
                $rows = [[
                    'installment_no' => $n['installment_no'], 'due_date' => $n['due_date'],
                    'emi_amount' => $n['emi_amount'], 'paid_amount' => $n['paid_amount'], 'penalty_amount' => 0,
                ]];
            }
            $l['installments'] = array_map(function ($r) use ($today) {
                $emi  = (float)$r['emi_amount'];
                $paid = (float)$r['paid_amount'];
                $late = (int)floor((strtotime($today) - strtotime($r['due_date'])) / 86400);
                return [
                    'installment_no' => (int)$r['installment_no'],
                    'due_date'       => $r['due_date'],
                    'emi_amount'     => round($emi, 2),
                    'paid_amount'    => round($paid, 2),
                    'balance'        => round(max(0, $emi - $paid), 2),
                    'penalty'        => round((float)$r['penalty_amount'], 2),
                    'days_late'      => max(0, $late),
                    'overdue'        => $late > 0,
                ];
            }, $rows);

            // The amount the payment page starts from: everything overdue when
            // the loan is behind, otherwise the next instalment.
            $l['amount_due'] = $o
                ? $l['overdue']['total']
                : ($l['next_due']['amount'] ?? $l['emi']);
            // Never more than the loan can take (submit() refuses above this).
            $l['amount_due'] = min($l['amount_due'], round($l['outstanding_balance'] + $l['penalty_amount'], 2));
        }
        return $loans;
    }

    private const LIST_COLS = 'id, customer_id, profile_id, customer_name, loan_id, loan_number, amount, method, reference,
        (proof IS NOT NULL) AS has_proof, note, status, reject_reason, collection_id, created_at, reviewed_at';

    private static function cast(array $r): array
    {
        $r['amount'] = (float)$r['amount'];
        $r['has_proof'] = (bool)$r['has_proof'];
        return $r;
    }

    public static function forProfile(string $profileId): array
    {
        self::ensureSchema();
        $st = Database::pdo()->prepare('SELECT ' . self::LIST_COLS . ' FROM online_payments WHERE profile_id = ? ORDER BY created_at DESC LIMIT 50');
        $st->execute([$profileId]);
        return array_map([self::class, 'cast'], $st->fetchAll());
    }

    public static function submit(array $profile, array $b): array
    {
        self::ensureSchema();
        if (!PaymentDetails::usable(self::settings())) json_error('Online payment is not set up by your lender yet.', 400);

        $loanId = (string)($b['loan_id'] ?? '');
        $loan = null;
        foreach (self::customerLoans($profile) as $l) {
            if ($l['id'] === $loanId) $loan = $l;
        }
        if (!$loan) json_error('Choose one of your active loans', 400);

        $amount = round((float)($b['amount'] ?? 0), 2);
        if ($amount <= 0) json_error('Enter the amount you paid', 400);
        // The customer does not choose the amount: it is what the loan owes
        // now (overdue EMIs + late fee, else the next EMI), the same figure
        // the page shows and puts in the QR. A different figure means the page
        // was stale or the request was edited.
        $due = round((float)($loan['amount_due'] ?? 0), 2);
        if ($due > 0 && abs($amount - $due) > 0.01) {
            json_error('The amount due on this loan is ₹' . number_format($due, 2) . '. Please refresh the page and pay that amount.', 400);
        }
        $ceiling = $loan['outstanding_balance'] + $loan['penalty_amount'];
        if ($ceiling > 0 && $amount > $ceiling + 0.01) {
            json_error('That is more than this loan\'s balance of ₹' . number_format($ceiling, 2), 400);
        }

        $method = ($b['method'] ?? 'upi') === 'bank' ? 'bank' : 'upi';
        $ref = trim((string)($b['reference'] ?? ''));
        if (strlen($ref) < 4 || strlen($ref) > 100) json_error('Enter the UPI transaction ID / UTR number', 400);

        // The screenshot is mandatory: a UTR alone cannot be checked by the
        // office without opening the bank app, and a typo in it looks the
        // same as a payment that never happened.
        $proof = $b['proof'] ?? null;
        if ($proof === null || $proof === '') {
            json_error('Attach the payment screenshot', 400);
        }
        if (!is_string($proof) || !preg_match('#^data:image/(png|jpe?g|webp);base64,#', $proof)) {
            json_error('The payment screenshot must be an image', 400);
        }
        if (strlen($proof) > self::MAX_PROOF_BYTES) json_error('The screenshot is too large', 400);

        $pdo = Database::pdo();
        $dupe = $pdo->prepare("SELECT COUNT(*) FROM online_payments WHERE reference = ? AND status <> 'rejected'");
        $dupe->execute([$ref]);
        if ((int)$dupe->fetchColumn() > 0) json_error('This transaction ID has already been submitted', 409);

        $id = uuid4();
        $note = trim((string)($b['note'] ?? ''));
        $pdo->prepare('INSERT INTO online_payments
            (id, customer_id, profile_id, customer_name, loan_id, loan_number, amount, method, reference, proof, note, status, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, \'pending\', ?)')
          ->execute([
              $id, $profile['customer_id'], $profile['id'], $profile['full_name'] ?? null,
              $loan['id'], $loan['loan_number'], $amount, $method, $ref, $proof, $note ?: null, date('Y-m-d H:i:s'),
          ]);

        // Every admin, plus the agent who holds the loan.
        $to = $pdo->query("SELECT id FROM profiles WHERE role = 'admin' AND COALESCE(delflag, 0) = 0 AND status = 'active'")
                  ->fetchAll(PDO::FETCH_COLUMN);
        $agent = $pdo->prepare('SELECT assigned_agent FROM loans WHERE id = ?');
        $agent->execute([$loan['id']]);
        if ($a = $agent->fetchColumn()) $to[] = $a;
        self::notify(array_unique($to), 'Online payment to verify: ₹' . number_format($amount, 2),
            ($profile['full_name'] ?? 'A customer') . " paid ₹" . number_format($amount, 2) . " for loan {$loan['loan_number']} by "
            . strtoupper($method) . " (ref $ref). Verify it under Online Payments.", 'approval');

        return self::cast(self::row($id, true));
    }

    // -------------------------------------------------------------- admin

    public static function all(): array
    {
        self::ensureSchema();
        return array_map([self::class, 'cast'], Database::pdo()->query(
            'SELECT ' . self::LIST_COLS . " FROM online_payments ORDER BY (status = 'pending') DESC, created_at DESC LIMIT 300"
        )->fetchAll());
    }

    private static function row(string $id, bool $list = false): ?array
    {
        $st = Database::pdo()->prepare('SELECT ' . ($list ? self::LIST_COLS : '*') . ' FROM online_payments WHERE id = ?');
        $st->execute([$id]);
        return $st->fetch() ?: null;
    }

    public static function proof(string $id): ?string
    {
        self::ensureSchema();
        return self::row($id)['proof'] ?? null;
    }

    /** Approve: record it as a collection on the loan, exactly like one taken by hand. */
    public static function approve(string $id, array $claims): array
    {
        self::ensureSchema();
        $p = self::row($id);
        if (!$p) json_error('Payment not found', 404);
        if ($p['status'] !== 'pending') json_error('This payment was already ' . $p['status'], 409);

        $pdo = Database::pdo();
        $loanSt = $pdo->prepare('SELECT * FROM loans WHERE id = ? AND COALESCE(delflag, 0) = 0');
        $loanSt->execute([$p['loan_id']]);
        $loan = $loanSt->fetch();
        if (!$loan) json_error('The loan for this payment no longer exists', 404);

        $by = Profile::firstRaw(' WHERE id = ?', [$claims['sub'] ?? '']);
        $max = (int)$pdo->query(
            "SELECT COALESCE(MAX(CAST(REGEXP_REPLACE(`receipt_number`, '[^0-9]', '') AS UNSIGNED)), 0) FROM `collections`"
        )->fetchColumn();
        $collectionId = uuid4();

        // Split the payment the way the customer was asked for it: the late fee
        // first, the rest against the EMIs. The amount was "overdue EMIs + late
        // fee", but the receipt used to be written with no fee portion, so
        // LoanRecalc put every rupee on the instalments — the fee part spilled
        // onto the next, not-yet-due EMI and cut the loan balance, while the
        // fee itself stayed unpaid. On FV001 that was ₹400 off instalment #5
        // and the same ₹400 still showing as a penalty.
        $amount     = round((float)$p['amount'], 2);
        $feeOwed    = round(max(0.0, (float)($loan['penalty_amount'] ?? 0)), 2);
        $feePortion = min($feeOwed, $amount);

        $pdo->beginTransaction();
        try {
            Collection::insertRows([[
                'id'                => $collectionId,
                'receipt_number'    => 'RCP-' . ($max + 1),
                'loan_id'           => $loan['id'],
                'customer_id'       => $loan['customer_id'],
                'customer_name'     => $loan['customer_name'],
                'loan_number'       => $loan['loan_number'],
                'collection_amount' => $amount,
                'penalty_amount'    => $feePortion,
                'payment_method'    => $p['method'] === 'bank' ? 'bank' : 'upi',
                'collection_date'   => date('Y-m-d'),
                // Paid straight into the company's account: no agent is
                // holding this cash, so it must not show up in a handover.
                'agent_id'          => null,
                'agent_name'        => 'Online payment',
                'notes'             => 'Online payment · ref ' . $p['reference']
                                     . ($by ? ' · verified by ' . $by['full_name'] : ''),
                'proof_url'         => $p['proof'],
            ]]);
            $pdo->prepare("UPDATE online_payments SET status = 'approved', collection_id = ?, reviewed_at = ?, reviewed_by = ? WHERE id = ?")
                ->execute([$collectionId, date('Y-m-d H:i:s'), $claims['sub'] ?? null, $id]);
            $pdo->commit();
        } catch (\Throwable $e) {
            if ($pdo->inTransaction()) $pdo->rollBack();
            throw $e;
        }
        LoanRecalc::syncMany([$loan['id']]);

        if ($p['profile_id']) {
            self::notify([$p['profile_id']], 'Payment received: ₹' . number_format((float)$p['amount'], 2),
                "Your payment for loan {$loan['loan_number']} (ref {$p['reference']}) has been verified and added to your account.", 'info');
        }
        return self::cast(self::row($id, true));
    }

    public static function reject(string $id, string $reason, array $claims): void
    {
        self::ensureSchema();
        $p = self::row($id);
        if (!$p) json_error('Payment not found', 404);
        if ($p['status'] !== 'pending') json_error('This payment was already ' . $p['status'], 409);
        $reason = trim($reason);
        if ($reason === '') json_error('Please give a reason so the customer knows what to fix', 400);

        Database::pdo()->prepare("UPDATE online_payments SET status = 'rejected', reject_reason = ?, reviewed_at = ?, reviewed_by = ? WHERE id = ?")
            ->execute([$reason, date('Y-m-d H:i:s'), $claims['sub'] ?? null, $id]);
        if ($p['profile_id']) {
            self::notify([$p['profile_id']], 'Payment not verified',
                "Your payment of ₹" . number_format((float)$p['amount'], 2) . " (ref {$p['reference']}) could not be verified: $reason", 'reminder');
        }
    }

    private static function notify(array $userIds, string $title, string $msg, string $type): void
    {
        $st = Database::pdo()->prepare(
            'INSERT INTO notifications (id, user_id, title, message, type, `read`, created_at) VALUES (?, ?, ?, ?, ?, 0, ?)'
        );
        foreach ($userIds as $uid) {
            if (!$uid) continue;
            try {
                $st->execute([uuid4(), $uid, mb_substr($title, 0, 191), $msg, $type, date('Y-m-d H:i:s')]);
            } catch (\Throwable $e) {
                error_log('Gateway notification failed: ' . $e->getMessage());
            }
        }
    }
}
