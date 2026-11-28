<?php
// ============================================================
//  Plan payments (manual UPI / bank transfer, approved by the Super Admin).
//
//  A company admin picks a plan, pays to CloudHawk's UPI ID or bank account,
//  and submits the transaction reference (UTR) with an optional screenshot.
//  That creates a `pending` row in finvexa_master.payments and alerts the
//  Super Admin. Nothing unlocks until the Super Admin approves it; approval
//  assigns the plan (same as LicenseController ?action=assign_plan).
// ============================================================

class Billing
{
    /** CloudHawk's own payment details, shown to companies paying for a plan. See PaymentDetails. */
    public const SETTING_KEYS = PaymentDetails::KEYS;
    private const MAX_PROOF_BYTES = 3_000_000; // base64 data URL

    // -------------------------------------------------------------- settings

    public static function settings(): array
    {
        $out = array_fill_keys(self::SETTING_KEYS, '');
        foreach (Tenant::master()->query('SELECT `key`, `value` FROM platform_settings') as $r) {
            if (array_key_exists($r['key'], $out)) $out[$r['key']] = (string)$r['value'];
        }
        return $out;
    }

    public static function saveSettings(array $b): array
    {
        $v = PaymentDetails::clean($b);

        // All or nothing: a failure part-way must not leave half the details saved.
        $m = Tenant::master();
        $m->beginTransaction();
        try {
            $st = $m->prepare('REPLACE INTO platform_settings (`key`, `value`) VALUES (?, ?)');
            foreach ($v as $k => $val) $st->execute([$k, $val]);
            // The old free-text bank box is replaced by the fields above.
            $m->exec("DELETE FROM platform_settings WHERE `key` = 'bank_details'");
            $m->commit();
        } catch (\Throwable $e) {
            $m->rollBack();
            throw $e;
        }
        return self::settings();
    }

    // -------------------------------------------------------------- payments

    private const LIST_COLS = 'p.id, p.tenant_id, p.plan_id, p.plan_name, p.amount, p.duration_days, p.method, p.reference,
        (p.proof IS NOT NULL) AS has_proof, p.note, p.status, p.reject_reason, p.submitted_name, p.submitted_email,
        p.created_at, p.reviewed_at';

    private static function cast(array $r): array
    {
        $r['id'] = (int)$r['id'];
        $r['amount'] = (float)$r['amount'];
        $r['duration_days'] = (int)$r['duration_days'];
        $r['has_proof'] = (bool)$r['has_proof'];
        return $r;
    }

    public static function forTenant(string $tid): array
    {
        $st = Tenant::master()->prepare('SELECT ' . self::LIST_COLS . ' FROM payments p WHERE p.tenant_id = ? ORDER BY p.created_at DESC');
        $st->execute([$tid]);
        return array_map([self::class, 'cast'], $st->fetchAll());
    }

    /** Every payment with its company name, pending first. */
    public static function all(): array
    {
        $rows = Tenant::master()->query(
            'SELECT ' . self::LIST_COLS . ', t.company_name
               FROM payments p LEFT JOIN tenants t ON t.id = p.tenant_id
              ORDER BY (p.status = \'pending\') DESC, p.created_at DESC'
        )->fetchAll();
        return array_map([self::class, 'cast'], $rows);
    }

    public static function find(int $id): ?array
    {
        $st = Tenant::master()->prepare('SELECT * FROM payments WHERE id = ?');
        $st->execute([$id]);
        return $st->fetch() ?: null;
    }

    public static function submit(array $tenant, array $profile, array $b): array
    {
        $plan = Plan::find((int)($b['plan_id'] ?? 0));
        if (!$plan || !(int)$plan['is_active']) json_error('Please choose an available plan', 400);

        $method = ($b['method'] ?? 'upi') === 'bank' ? 'bank' : 'upi';
        $ref = trim((string)($b['reference'] ?? ''));
        if (strlen($ref) < 4 || strlen($ref) > 100) json_error('Enter the UPI transaction ID / UTR number', 400);

        $proof = $b['proof'] ?? null;
        if ($proof !== null && $proof !== '') {
            if (!is_string($proof) || !preg_match('#^data:image/(png|jpe?g|webp);base64,#', $proof)) {
                json_error('The payment screenshot must be an image', 400);
            }
            if (strlen($proof) > self::MAX_PROOF_BYTES) json_error('The screenshot is too large', 400);
        } else {
            $proof = null;
        }

        $m = Tenant::master();
        $pending = $m->prepare("SELECT COUNT(*) FROM payments WHERE tenant_id = ? AND status = 'pending'");
        $pending->execute([$tenant['id']]);
        if ((int)$pending->fetchColumn() > 0) {
            json_error('You already have a payment waiting for approval. We will review it shortly.', 409);
        }
        $dupe = $m->prepare("SELECT COUNT(*) FROM payments WHERE reference = ? AND status <> 'rejected'");
        $dupe->execute([$ref]);
        if ((int)$dupe->fetchColumn() > 0) json_error('This transaction ID has already been submitted', 409);

        $note = trim((string)($b['note'] ?? ''));
        $m->prepare('INSERT INTO payments
            (tenant_id, plan_id, plan_name, amount, duration_days, method, reference, proof, note, status,
             submitted_by, submitted_name, submitted_email, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, \'pending\', ?, ?, ?, ?)')
          ->execute([
              $tenant['id'], (int)$plan['id'], $plan['name'], $plan['price'], (int)$plan['duration_days'],
              $method, $ref, $proof, $note ?: null,
              $profile['id'] ?? null, $profile['full_name'] ?? null, $profile['email'] ?? null, date('Y-m-d H:i:s'),
          ]);
        $id = (int)$m->lastInsertId();

        $amount = '₹' . number_format((float)$plan['price'], 2);
        Registration::alertSuperadmins(
            "Payment received: {$tenant['company_name']} — {$plan['name']}",
            'New plan payment to approve',
            "{$tenant['company_name']} paid $amount for the {$plan['name']} plan and is waiting for approval.",
            [
                'Company'      => $tenant['company_name'],
                'Plan'         => $plan['name'],
                'Amount'       => $amount,
                'Method'       => strtoupper($method),
                'Reference'    => $ref,
                'Submitted by' => trim(($profile['full_name'] ?? '') . ' ' . ($profile['email'] ?? '')),
                'Screenshot'   => $proof ? 'Attached (view in the app)' : 'Not attached',
            ],
            'Check the amount reached your account, then approve or reject it under <b>Companies &amp; Plans → Payments</b>.'
        );

        return self::cast(self::listRow($id));
    }

    private static function listRow(int $id): array
    {
        $st = Tenant::master()->prepare('SELECT ' . self::LIST_COLS . ' FROM payments p WHERE p.id = ?');
        $st->execute([$id]);
        return $st->fetch();
    }

    /** Approve: mark paid and put the company on the plan. */
    public static function approve(int $id, ?string $by): array
    {
        $p = self::find($id);
        if (!$p) json_error('Payment not found', 404);
        if ($p['status'] !== 'pending') json_error('This payment was already ' . $p['status'], 409);
        $t = Tenant::find($p['tenant_id']);
        if (!$t) json_error('The company for this payment no longer exists', 404);

        // A paid period that is still running is extended; otherwise (trial,
        // expired, suspended) the plan starts today.
        $s = License::status($t);
        $stack = $s['status'] === 'active' && !empty($s['expires_at']) && strtotime($s['expires_at']) > time();
        $base = $stack ? strtotime($s['expires_at']) : time();
        $days = (int)$p['duration_days'];
        $planId = $p['plan_id'] && Plan::find((int)$p['plan_id']) ? (int)$p['plan_id'] : null;

        $license = License::update($t['id'], [
            'plan'       => 'active',
            'plan_id'    => $planId,
            'starts_at'  => $stack ? $s['starts_at'] : date('Y-m-d H:i:s'),
            'expires_at' => $days > 0 ? date('Y-m-d H:i:s', strtotime("+$days days", $base)) : null,
        ], $by);

        Tenant::master()->prepare("UPDATE payments SET status = 'approved', reviewed_at = ?, reviewed_by = ? WHERE id = ?")
            ->execute([date('Y-m-d H:i:s'), $by, $id]);

        $until = $license['expires_at'] ? date('d M Y', strtotime($license['expires_at'])) : 'no end date';
        self::mailCompany($p, "Payment approved — {$p['plan_name']} plan is active",
            'Your plan is active',
            "Thank you! Your payment for the {$p['plan_name']} plan has been approved. NambikkaiFin is fully unlocked for {$t['company_name']}.",
            ['Plan' => $p['plan_name'], 'Amount' => '₹' . number_format((float)$p['amount'], 2), 'Valid until' => $until, 'Reference' => $p['reference']],
            'Sign in to continue where you left off.', 'PAYMENT APPROVED');

        return $license;
    }

    public static function reject(int $id, string $reason, ?string $by): void
    {
        $p = self::find($id);
        if (!$p) json_error('Payment not found', 404);
        if ($p['status'] !== 'pending') json_error('This payment was already ' . $p['status'], 409);
        $reason = trim($reason);
        if ($reason === '') json_error('Please give a reason so the company knows what to fix', 400);

        Tenant::master()->prepare("UPDATE payments SET status = 'rejected', reject_reason = ?, reviewed_at = ?, reviewed_by = ? WHERE id = ?")
            ->execute([$reason, date('Y-m-d H:i:s'), $by, $id]);

        $t = Tenant::find($p['tenant_id']);
        self::mailCompany($p, "Payment not approved — {$p['plan_name']} plan",
            'We could not approve your payment',
            "Your payment for the {$p['plan_name']} plan" . ($t ? " ({$t['company_name']})" : '') . " was not approved: $reason",
            ['Plan' => $p['plan_name'], 'Reference' => $p['reference'], 'Reason' => $reason],
            'You can submit the payment again from the Subscription page, or reply to this email.', 'PAYMENT UPDATE');
    }

    public static function proof(int $id): ?string
    {
        $p = self::find($id);
        return $p['proof'] ?? null;
    }

    private static function mailCompany(array $p, string $subject, string $heading, string $msg, array $rows, string $foot, string $eyebrow = 'SUBSCRIPTION'): void
    {
        $to = $p['submitted_email'] ?: (Tenant::find($p['tenant_id'])['owner_email'] ?? null);
        if (!$to || !Mailer::configured()) return;
        Mailer::send($to, $subject, $msg,
            Registration::emailHtml($heading, htmlspecialchars($msg, ENT_QUOTES, 'UTF-8'), Registration::rowsHtml($rows), $foot, $eyebrow, $to));
    }
}
