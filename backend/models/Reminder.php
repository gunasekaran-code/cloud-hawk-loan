<?php
// Payment reminders are a *derived* view over repayment_schedule + loans +
// customers, driven by the Settings ▸ Payment Reminders configuration
// (reminder_days, reminder_time, reminder_template, auto_reminders_enabled).
// This model lists the EMIs that fall due within the reminder window (plus any
// already-overdue ones) and can dispatch a notification to each customer's
// linked login using the configured template.

class Reminder extends Model
{
    // Borrow repayment_schedule column metadata; reads use the joins below.
    protected static string $table = 'repayment_schedule';

    /**
     * EMIs due within `reminder_days` from today (upcoming) and any past-due
     * unpaid installments, joined to the loan and customer. Soonest first.
     */
    public static function due(int $daysBefore = 3): array
    {
        $daysBefore = max(0, min(60, $daysBefore));
        $today  = date('Y-m-d');
        $window = date('Y-m-d', strtotime("+$daysBefore days"));

        $sql = "
            SELECT
                s.id            AS schedule_id,
                s.loan_id,
                s.installment_no,
                s.due_date,
                s.emi_amount,
                s.balance,
                s.status,
                l.loan_number,
                l.customer_id,
                l.customer_name,
                l.assigned_agent,
                c.mobile,
                DATEDIFF(s.due_date, ?) AS days_until
            FROM repayment_schedule s
            JOIN loans l       ON l.id = s.loan_id AND l.delflag = 0 AND l.status <> 'closed'
            LEFT JOIN customers c ON c.id = l.customer_id AND c.delflag = 0
            WHERE s.delflag = 0 AND s.status <> 'paid'
              AND s.due_date IS NOT NULL
              AND s.due_date <= ?
            ORDER BY s.due_date ASC
        ";
        $stmt = Database::pdo()->prepare($sql);
        $stmt->execute([$today, $window]);
        $rows = $stmt->fetchAll(PDO::FETCH_ASSOC);

        foreach ($rows as &$r) {
            $r['emi_amount'] = (float)$r['emi_amount'];
            $r['balance']    = (float)$r['balance'];
            $r['days_until'] = (int)$r['days_until'];
            $r['overdue']    = $r['days_until'] < 0;
        }
        return $rows;
    }

    // ------------------------------------------------------------------
    //  Email reminders: the day before an instalment falls due, and on the
    //  day itself. Due 25 Oct → one email on 24 Oct, one on 25 Oct.
    //
    //  Nothing here depends on someone pressing a button. It runs from cron
    //  (cron_reminders.php, every company) and from the app itself whenever
    //  an admin or agent has it open (POST reminders.php?action=email_run),
    //  so mail goes out even on a host where cron was never set up. Both
    //  paths are safe to call as often as they like: every email is logged in
    //  `reminder_emails` against (loan, instalment, stage) before it is sent,
    //  and a unique key on those three is what stops a second copy.
    // ------------------------------------------------------------------

    /** Dates are Indian business days whatever the server's own clock says. */
    private const TZ = 'Asia/Kolkata';

    public static function ensureEmailLog(): void
    {
        static $done = false;
        if ($done) return;
        $done = true;
        Database::pdo()->exec("
            CREATE TABLE IF NOT EXISTS reminder_emails (
              id             CHAR(36)     NOT NULL PRIMARY KEY,
              loan_id        CHAR(36)     NOT NULL,
              installment_no INT          NOT NULL,
              stage          ENUM('before','due') NOT NULL,
              due_date       DATE         NOT NULL,
              customer_id    CHAR(36)     NULL,
              customer_name  VARCHAR(191) NULL,
              loan_number    VARCHAR(64)  NULL,
              email          VARCHAR(191) NOT NULL,
              amount         DECIMAL(14,2) NOT NULL DEFAULT 0,
              status         ENUM('sending','sent','failed') NOT NULL DEFAULT 'sending',
              attempts       INT          NOT NULL DEFAULT 0,
              sent_at        DATETIME     NULL,
              created_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
              UNIQUE KEY uniq_reminder_email (loan_id, installment_no, stage),
              INDEX idx_reminder_email_due (due_date)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
        ");
    }

    /**
     * Send the day-before and due-day emails for the selected company.
     *
     * Waits for Settings ▸ reminder_time unless $force, so a morning reminder
     * does not land at midnight just because cron fired then. A failed send is
     * retried on later runs, up to three attempts.
     */
    public static function emailRun(bool $force = false): array
    {
        $settings = Setting::current();
        if (empty($settings['auto_reminders_enabled'])) {
            return ['sent' => 0, 'failed' => 0, 'skipped' => 0, 'reason' => 'auto_reminders_disabled'];
        }
        if (!Mailer::configured()) {
            return ['sent' => 0, 'failed' => 0, 'skipped' => 0, 'reason' => 'smtp_not_configured'];
        }

        $tz    = new DateTimeZone(self::TZ);
        $now   = new DateTime('now', $tz);
        $today = $now->format('Y-m-d');
        $tomorrow = (clone $now)->modify('+1 day')->format('Y-m-d');

        $at = preg_match('/^(\d{1,2}):(\d{2})/', (string)($settings['reminder_time'] ?? '09:00'), $m)
            ? sprintf('%02d:%02d', $m[1], $m[2]) : '09:00';
        if (!$force && $now->format('H:i') < $at) {
            return ['sent' => 0, 'failed' => 0, 'skipped' => 0, 'reason' => 'before_reminder_time', 'at' => $at];
        }

        self::ensureEmailLog();
        $pdo = Database::pdo();

        // One row per (loan, instalment). The schedule can carry duplicate
        // rows for an instalment after a rebuild; any of them marked paid
        // means it is paid.
        $stmt = $pdo->prepare("
            SELECT s.loan_id, s.installment_no,
                   MIN(s.due_date)        AS due_date,
                   MAX(s.emi_amount)      AS emi_amount,
                   MAX(s.paid_amount)     AS paid_amount,
                   MAX(s.penalty_amount)  AS penalty_amount,
                   l.loan_number, l.customer_id, l.customer_name, l.loan_type,
                   c.full_name,
                   (SELECT p.email FROM profiles p
                     WHERE p.customer_id = l.customer_id AND p.role = 'customer'
                       AND p.delflag = 0 AND p.email IS NOT NULL AND p.email <> ''
                     LIMIT 1) AS email,
                   (SELECT p.id FROM profiles p
                     WHERE p.customer_id = l.customer_id AND p.role = 'customer' AND p.delflag = 0
                     LIMIT 1) AS user_id
              FROM repayment_schedule s
              JOIN loans l ON l.id = s.loan_id AND l.delflag = 0
                          AND l.status IN ('active', 'overdue')
              LEFT JOIN customers c ON c.id = l.customer_id AND c.delflag = 0
             WHERE s.delflag = 0 AND s.due_date IN (?, ?)
             GROUP BY s.loan_id, s.installment_no, l.loan_number, l.customer_id,
                      l.customer_name, l.loan_type, c.full_name
            HAVING SUM(s.status = 'paid') = 0
             ORDER BY due_date, l.loan_number
        ");
        $stmt->execute([$today, $tomorrow]);
        $rows = $stmt->fetchAll(PDO::FETCH_ASSOC);

        $company = trim((string)($settings['company_name'] ?? '')) ?: 'NambikkaiFin';
        $contact = trim((string)($settings['contact_number'] ?? ''));
        $sent = 0; $failed = 0; $skipped = 0; $noEmail = [];

        foreach ($rows as $r) {
            $email = trim((string)($r['email'] ?? ''));
            $name  = $r['full_name'] ?: ($r['customer_name'] ?: 'Customer');
            if ($email === '' || !filter_var($email, FILTER_VALIDATE_EMAIL)) {
                $noEmail[] = $name . ' (' . $r['loan_number'] . ')';
                $skipped++;
                continue;
            }

            $stage  = $r['due_date'] === $tomorrow ? 'before' : 'due';
            $amount = max(0, (float)$r['emi_amount'] - (float)$r['paid_amount']) + (float)$r['penalty_amount'];
            if ($amount <= 0) { $skipped++; continue; }

            // Claim the slot first. A unique-key hit means this email already
            // went out, or another run is sending it right now.
            $claim = $pdo->prepare("
                INSERT IGNORE INTO reminder_emails
                  (id, loan_id, installment_no, stage, due_date, customer_id, customer_name,
                   loan_number, email, amount, status, attempts, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'sending', 1, NOW())
            ");
            $claim->execute([uuid4(), $r['loan_id'], $r['installment_no'], $stage, $r['due_date'],
                             $r['customer_id'], $name, $r['loan_number'], $email, $amount]);
            if ($claim->rowCount() === 0) {
                // Retry an earlier failure, but not forever.
                $retry = $pdo->prepare("
                    UPDATE reminder_emails SET status = 'sending', attempts = attempts + 1
                     WHERE loan_id = ? AND installment_no = ? AND stage = ?
                       AND status = 'failed' AND attempts < 3
                ");
                $retry->execute([$r['loan_id'], $r['installment_no'], $stage]);
                if ($retry->rowCount() === 0) { $skipped++; continue; }
            }

            [$subject, $text, $html] = self::emailBody($stage, $name, $r, $amount, $company, $contact);
            $ok = Mailer::send($email, $subject, $text, $html);

            $pdo->prepare("
                UPDATE reminder_emails SET status = ?, sent_at = IF(? = 'sent', NOW(), sent_at)
                 WHERE loan_id = ? AND installment_no = ? AND stage = ?
            ")->execute([$ok ? 'sent' : 'failed', $ok ? 'sent' : 'failed', $r['loan_id'], $r['installment_no'], $stage]);

            if ($ok) {
                $sent++;
                // The same message in the customer's app inbox.
                if (!empty($r['user_id'])) {
                    $pdo->prepare("
                        INSERT INTO notifications (id, user_id, title, message, type, `read`, created_at)
                        VALUES (?, ?, ?, ?, 'emi_due', 0, NOW())
                    ")->execute([uuid4(), $r['user_id'], $subject, $text]);
                }
            } else {
                $failed++;
            }
        }

        return [
            'sent' => $sent, 'failed' => $failed, 'skipped' => $skipped,
            'no_email' => $noEmail, 'today' => $today, 'tomorrow' => $tomorrow,
        ];
    }

    /** Recent reminder emails, newest first, for the Settings screen. */
    public static function emailLog(int $limit = 50): array
    {
        self::ensureEmailLog();
        $limit = max(1, min(200, $limit));
        return Database::pdo()->query("
            SELECT loan_number, customer_name, email, installment_no, due_date, stage,
                   amount, status, attempts, sent_at, created_at
              FROM reminder_emails
             ORDER BY created_at DESC
             LIMIT $limit
        ")->fetchAll(PDO::FETCH_ASSOC);
    }

    /** @return array{0:string,1:string,2:string} subject, plain text, html */
    private static function emailBody(string $stage, string $name, array $r, float $amount, string $company, string $contact): array
    {
        $due   = (new DateTime($r['due_date']))->format('d M Y');
        $amt   = 'Rs. ' . number_format($amount, 2);
        $amtH  = '&#8377;' . number_format($amount, 2);
        $when  = $stage === 'before' ? 'tomorrow' : 'today';
        $subject = $stage === 'before'
            ? "Reminder: EMI of $amt due tomorrow ($due) - {$r['loan_number']}"
            : "EMI due today ($due) - {$r['loan_number']}";

        $text = "Dear $name,\n\n"
              . "This is a reminder that your EMI for loan {$r['loan_number']} "
              . "(instalment #{$r['installment_no']}) of $amt is due $when, $due.\n"
              . ((float)$r['penalty_amount'] > 0 ? "This includes a pending penalty of Rs. " . number_format((float)$r['penalty_amount'], 2) . ".\n" : '')
              . "Please pay on time to avoid a late penalty.\n\n"
              . ($contact ? "For any questions call $contact.\n\n" : '')
              . "Thank you,\n$company";

        $e = fn($s) => htmlspecialchars((string)$s, ENT_QUOTES, 'UTF-8');
        $accent = $stage === 'before' ? '#a87615' : '#be123c';
        $headline = $stage === 'before' ? 'Your EMI is due tomorrow' : 'Your EMI is due today';
        $html = '<!doctype html><html><body style="margin:0;background:#f4f5f7;font-family:Arial,Helvetica,sans-serif;color:#0f172a">'
              . '<table width="100%" cellpadding="0" cellspacing="0" style="padding:24px 12px"><tr><td align="center">'
              . '<table width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;background:#fff;border-radius:12px;overflow:hidden;border:1px solid #e5e7eb">'
              . '<tr><td style="background:' . $accent . ';color:#fff;padding:18px 24px;font-size:18px;font-weight:bold">' . $e($company) . '</td></tr>'
              . '<tr><td style="padding:24px">'
              . '<p style="margin:0 0 6px;font-size:20px;font-weight:bold;color:' . $accent . '">' . $headline . '</p>'
              . '<p style="margin:0 0 18px;font-size:14px;color:#475569">Dear ' . $e($name) . ', this is a friendly reminder for your loan repayment.</p>'
              . '<table width="100%" cellpadding="8" cellspacing="0" style="font-size:14px;border:1px solid #e5e7eb;border-radius:8px">'
              . '<tr><td style="color:#64748b">Loan number</td><td align="right"><b>' . $e($r['loan_number']) . '</b></td></tr>'
              . '<tr><td style="color:#64748b;border-top:1px solid #f1f5f9">Instalment</td><td align="right" style="border-top:1px solid #f1f5f9">#' . (int)$r['installment_no'] . '</td></tr>'
              . '<tr><td style="color:#64748b;border-top:1px solid #f1f5f9">Due date</td><td align="right" style="border-top:1px solid #f1f5f9"><b>' . $e($due) . '</b></td></tr>'
              . ((float)$r['penalty_amount'] > 0
                    ? '<tr><td style="color:#be123c;border-top:1px solid #f1f5f9">Includes penalty</td><td align="right" style="color:#be123c;border-top:1px solid #f1f5f9">&#8377;' . number_format((float)$r['penalty_amount'], 2) . '</td></tr>'
                    : '')
              . '<tr><td style="border-top:1px solid #e5e7eb;font-weight:bold">Amount due</td><td align="right" style="border-top:1px solid #e5e7eb;font-size:18px;font-weight:bold;color:' . $accent . '">' . $amtH . '</td></tr>'
              . '</table>'
              . '<p style="margin:18px 0 0;font-size:13px;color:#475569">Please pay on time to avoid a late penalty.'
              . ($contact ? ' For any questions call <b>' . $e($contact) . '</b>.' : '') . '</p>'
              . '</td></tr>'
              . '<tr><td style="padding:14px 24px;background:#f8fafc;font-size:11px;color:#94a3b8">Automated reminder from ' . $e($company) . '. Please ignore if already paid.</td></tr>'
              . '</table></td></tr></table></body></html>';

        return [$subject, $text, $html];
    }

    /**
     * Create a reminder notification for each due EMI, addressed to the
     * customer's linked login. Idempotent per day: a loan+installment that
     * already got a reminder today is skipped. Returns the number sent.
     */
    public static function dispatch(array $settings): array
    {
        if (empty($settings['auto_reminders_enabled'])) {
            return ['sent' => 0, 'skipped' => 0, 'reason' => 'auto_reminders_disabled'];
        }
        $days     = (int)($settings['reminder_days'] ?? 3);
        $template = (string)($settings['reminder_template'] ?? '')
            ?: 'Dear Customer, your EMI of {amount} for loan {loan_number} is due on {due_date}. Please pay on time.';

        $pdo  = Database::pdo();
        $rows = self::due($days);
        $sent = 0; $skipped = 0;
        $seenLoans = [];

        foreach ($rows as $r) {
            // One reminder per loan — rows are ordered by due date, so the first
            // row for a loan is its nearest/earliest unpaid installment.
            if (isset($seenLoans[$r['loan_id']])) { continue; }
            $seenLoans[$r['loan_id']] = true;

            if (empty($r['customer_id'])) { $skipped++; continue; }

            // Resolve the customer's login profile.
            $ps = $pdo->prepare("SELECT id FROM profiles WHERE customer_id = ? AND role = 'customer' AND delflag = 0 LIMIT 1");
            $ps->execute([$r['customer_id']]);
            $userId = $ps->fetchColumn();
            if (!$userId) { $skipped++; continue; }

            $title = 'EMI Payment Reminder';
            $body  = strtr($template, [
                '{amount}'      => '₹' . number_format($r['balance'] ?: $r['emi_amount'], 0),
                '{loan_number}' => $r['loan_number'],
                '{due_date}'    => $r['due_date'],
            ]);

            // De-dupe: same loan reminder already created today?
            $dupe = $pdo->prepare("
                SELECT COUNT(*) FROM notifications
                WHERE user_id = ? AND type IN ('reminder','emi_due')
                  AND message = ? AND DATE(created_at) = CURDATE()
            ");
            $dupe->execute([$userId, $body]);
            if ((int)$dupe->fetchColumn() > 0) { $skipped++; continue; }

            $type = $r['overdue'] ? 'overdue' : 'emi_due';
            $ins = $pdo->prepare("
                INSERT INTO notifications (id, user_id, title, message, type, `read`, created_at)
                VALUES (?, ?, ?, ?, ?, 0, NOW())
            ");
            $ins->execute([uuid4(), $userId, $title, $body, $type]);
            $sent++;
        }
        return ['sent' => $sent, 'skipped' => $skipped];
    }
}
