<?php
// ============================================================
//  Self-service sign-up, held in finvexa_master.registrations until the
//  email address is proven with a 6-digit code. Nothing is created in a
//  company database before that: verify() is what provisions the company.
// ============================================================

class Registration
{
    public const CODE_TTL      = 600; // seconds a code stays valid
    public const RESEND_AFTER  = 60;  // seconds between sends
    public const MAX_ATTEMPTS  = 5;   // wrong codes before a new one is needed
    public const MAX_SENDS     = 6;   // codes per sign-up before starting over

    public static function find(string $email): ?array
    {
        $st = Tenant::master()->prepare('SELECT * FROM registrations WHERE email = ?');
        $st->execute([strtolower(trim($email))]);
        return $st->fetch() ?: null;
    }

    public static function pending(string $email): bool
    {
        return self::find($email) !== null;
    }

    /** All sign-ups still waiting for their code, newest first. */
    public static function allPending(): array
    {
        return Tenant::master()->query(
            'SELECT email, company_name, full_name, mobile, code_expires, attempts, send_count, last_sent_at, created_at
               FROM registrations ORDER BY created_at DESC'
        )->fetchAll();
    }

    /** Store (or refresh) a sign-up with a new code. Returns the plain code. */
    public static function save(array $data, bool $isResend): string
    {
        $code = (string)random_int(100000, 999999);
        $now  = date('Y-m-d H:i:s');
        $exp  = date('Y-m-d H:i:s', time() + self::CODE_TTL);
        $hash = password_hash($code, PASSWORD_BCRYPT);

        if ($isResend) {
            Tenant::master()->prepare(
                'UPDATE registrations SET code_hash = ?, code_expires = ?, attempts = 0,
                        send_count = send_count + 1, last_sent_at = ? WHERE email = ?'
            )->execute([$hash, $exp, $now, $data['email']]);
        } else {
            Tenant::master()->prepare(
                'REPLACE INTO registrations
                   (email, company_name, full_name, mobile, password_hash, code_hash, code_expires, attempts, send_count, last_sent_at, created_at)
                 VALUES (?, ?, ?, ?, ?, ?, ?, 0, 1, ?, ?)'
            )->execute([
                $data['email'], $data['company_name'], $data['full_name'], $data['mobile'],
                $data['password_hash'], $hash, $exp, $now, $now,
            ]);
        }
        return $code;
    }

    public static function delete(string $email): bool
    {
        $st = Tenant::master()->prepare('DELETE FROM registrations WHERE email = ?');
        $st->execute([$email]);
        return $st->rowCount() === 1;
    }

    public static function restore(array $row): void
    {
        $cols = array_keys($row);
        Tenant::master()->prepare(
            'REPLACE INTO registrations (`' . implode('`,`', $cols) . '`) VALUES (' . implode(',', array_fill(0, count($cols), '?')) . ')'
        )->execute(array_values($row));
    }

    public static function bumpAttempts(string $email): void
    {
        Tenant::master()->prepare('UPDATE registrations SET attempts = attempts + 1 WHERE email = ?')->execute([$email]);
    }

    // ------------------------------------------------------------------ mail

    public static function sendCode(string $email, string $name, string $code, string $company = ''): bool
    {
        if (!Mailer::configured()) return false;
        $e = [EmailTemplate::class, 'e'];
        $first = trim(explode(' ', trim($name))[0] ?? '') ?: 'there';
        $biz = $company !== '' ? $company : 'your business';
        $days = max(1, (int)config('trial_days'));

        // The code leads the subject so it can be read from the inbox list.
        $subject = "$code is your NambikkaiFin verification code";
        $text = "Hi $first,\n\n"
              . "Your NambikkaiFin verification code is: $code\n"
              . "It expires in 10 minutes.\n\n"
              . "Enter it on the sign-up screen and $biz gets its own private NambikkaiFin workspace "
              . "with a $days-day free trial.\n\n"
              . "Never share this code. CloudHawk will never ask you for it.\n"
              . "Didn't sign up? Ignore this email and nothing will be created.\n\n"
              . "— Team NambikkaiFin, CloudHawk";

        $html = EmailTemplate::layout([
            'eyebrow'   => 'EMAIL VERIFICATION',
            'preheader' => "$code is your code. It expires in 10 minutes — enter it to finish setting up $biz.",
            'title'     => "One step to go, $first",
            'intro'     => 'You\'re setting up <strong style="color:#1d2440;">' . $e($biz) . '</strong> on NambikkaiFin. '
                         . 'Enter this code on the sign-up screen to confirm it\'s really you.',
            'body'      => EmailTemplate::codeBlock($code, 'Valid for <strong style="color:#ffffff;">10 minutes</strong>')
                         . EmailTemplate::steps('What happens next', [
                               ['Enter the code', 'Type these 6 digits on the NambikkaiFin sign-up screen.'],
                               ['Your workspace is created', "A private, secure space just for $biz — your data is never shared."],
                               ["$days days free, every feature", 'Loans, collections, chit groups, funds and reports — no card needed.'],
                           ])
                         . EmailTemplate::notice(
                               '<strong>Keep this code to yourself.</strong> CloudHawk will never call or message you asking for it.',
                               'warn'
                           ),
            'footnote'  => 'Didn\'t try to sign up? You can safely ignore this email — no account is created without this code.',
            'to'        => $email,
        ]);

        return Mailer::send($email, $subject, $text, $html);
    }

    /**
     * Tell CloudHawk a company just signed up: an email to every Super Admin
     * (plus `superadmin_notify_email`) and a bell notification in the app.
     */
    public static function notifySuperadmins(array $tenant): void
    {
        $msg = sprintf(
            '%s (%s%s) registered and started a %d-day free trial, ending %s.',
            $tenant['owner_name'], $tenant['owner_email'],
            $tenant['owner_mobile'] ? ', ' . $tenant['owner_mobile'] : '',
            (int)$tenant['trial_days'], date('d M Y', strtotime($tenant['expires_at']))
        );
        self::alertSuperadmins('New registration: ' . $tenant['company_name'], 'New company registered', $msg, [
            'Company'    => $tenant['company_name'],
            'Owner'      => $tenant['owner_name'],
            'Email'      => $tenant['owner_email'],
            'Mobile'     => $tenant['owner_mobile'] ?: '—',
            'Trial ends' => date('d M Y, h:i A', strtotime($tenant['expires_at'])),
            'Company ID' => $tenant['id'],
        ], 'Manage this company under <b>Companies &amp; Plans</b> in the Super Admin panel.');
    }

    /**
     * Bell notification for every Super Admin, plus an email to each of them
     * and to `superadmin_notify_email`. Never throws: an alert that fails must
     * not undo the sign-up or payment that triggered it.
     */
    public static function alertSuperadmins(string $title, string $heading, string $msg, array $rows, string $footnote): void
    {
        $back = Tenant::id();
        Tenant::set(Tenant::DEFAULT_ID);
        try {
            License::ensureSchema();
            $admins = Database::pdo()->query(
                "SELECT id, email FROM profiles WHERE is_superadmin = 1 AND role = 'admin' AND COALESCE(delflag, 0) = 0"
            )->fetchAll();

            $ins = Database::pdo()->prepare(
                "INSERT INTO notifications (id, user_id, title, message, type, `read`, created_at) VALUES (?, ?, ?, ?, 'info', 0, ?)"
            );
            $to = [];
            foreach ($admins as $a) {
                $ins->execute([uuid4(), $a['id'], $title, $msg, date('Y-m-d H:i:s')]);
                if (!empty($a['email'])) $to[] = strtolower($a['email']);
            }
            $extra = trim((string)config('superadmin_notify_email'));
            if ($extra !== '') $to[] = strtolower($extra);

            if (Mailer::configured()) {
                $html = self::emailHtml($heading, htmlspecialchars($msg, ENT_QUOTES, 'UTF-8'), self::rowsHtml($rows), $footnote, 'SUPER ADMIN ALERT');
                foreach (array_unique($to) as $addr) {
                    Mailer::send($addr, $title, $msg, $html);
                }
            }
        } catch (\Throwable $e) {
            error_log('Super Admin alert failed: ' . $e->getMessage());
        } finally {
            Tenant::set($back);
        }
    }

    /** Label / value rows for the box in an email. */
    /** Label / value rows for an email (kept for callers; drawn by EmailTemplate). */
    public static function rowsHtml(array $rows): string
    {
        return EmailTemplate::rows($rows);
    }

    /** A standard Finvexa email around one block of content. */
    public static function emailHtml(string $heading, string $intro, string $boxHtml, string $footnote, string $eyebrow = 'FINVEXA', ?string $to = null): string
    {
        return EmailTemplate::layout([
            'eyebrow'   => $eyebrow,
            'preheader' => strip_tags(html_entity_decode($intro, ENT_QUOTES, 'UTF-8')),
            'title'     => $heading,
            'intro'     => $intro,
            'body'      => $boxHtml,
            'footnote'  => $footnote,
            'to'        => $to,
        ]);
    }
}
