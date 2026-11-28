<?php
// ============================================================
//  Trial / license state, per company.
//
//  Each company's row in finvexa_master.tenants decides whether it can use
//  the app:
//    plan = 'trial'     → usable until expires_at, then locked
//    plan = 'active'    → usable until expires_at (NULL = no end date)
//    plan = 'suspended' → locked
//
//  A company that registers starts on a 7-day trial (config `trial_days`).
//  Only the Super Admin can change any of it, through license.php. The master
//  database is not reachable through rest.php at all.
//
//  The Super Admin is an admin of the default company (CloudHawk's own) with
//  profiles.is_superadmin = 1, and is never locked out.
// ============================================================

class License
{
    private const PLANS = ['trial', 'active', 'suspended'];

    public static function reset(): void
    {
        // Kept for Tenant::set(); status is read fresh from the tenant row.
    }

    /** Add profiles.is_superadmin to the current company database if missing. */
    public static function ensureSchema(): void
    {
        static $done = [];
        $db = Database::scope();
        if (isset($done[$db])) return;
        $done[$db] = true;

        $pdo = Database::pdo();
        $col = $pdo->query("SHOW COLUMNS FROM profiles LIKE 'is_superadmin'")->fetch();
        if (!$col) {
            $pdo->exec("ALTER TABLE profiles ADD COLUMN is_superadmin TINYINT(1) NOT NULL DEFAULT 0 AFTER role");
        }
    }

    /** The state the frontend draws: plan, effective status, days left, locked. */
    public static function status(?array $tenant = null): array
    {
        $r = $tenant ?? Tenant::current();
        $plan = in_array($r['plan'] ?? '', self::PLANS, true) ? $r['plan'] : 'trial';
        $expires = !empty($r['expires_at']) ? strtotime($r['expires_at']) : null;
        $now = time();

        if ($plan === 'suspended') {
            $status = 'suspended';
        } elseif ($expires !== null && $expires <= $now) {
            $status = 'expired';
        } else {
            $status = $plan; // 'trial' | 'active'
        }

        // Rounded, not ceil'd: a daylight-saving change inside the window adds
        // an hour, and "7 days" must not read as 8. Never 0 while still open.
        $secs = $expires !== null ? $expires - $now : null;
        $daysLeft = $secs === null ? null : ($secs > 0 ? max(1, (int)round($secs / 86400)) : 0);

        return [
            'tenant_id'   => $r['id'] ?? Tenant::DEFAULT_ID,
            'plan'        => $plan,
            'status'      => $status,
            'locked'      => in_array($status, ['expired', 'suspended'], true),
            'trial_days'  => (int)($r['trial_days'] ?? 0),
            'starts_at'   => $r['starts_at'] ?? null,
            'expires_at'  => $r['expires_at'] ?? null,
            'days_left'   => $daysLeft,
            'client_name' => $r['company_name'] ?? null,
            'notes'       => $r['notes'] ?? null,
            'updated_at'  => $r['updated_at'] ?? null,
        ];
    }

    public static function locked(): bool
    {
        return self::status()['locked'];
    }

    /** Apply a change to one company. Callers must already have checked for a Super Admin. */
    public static function update(string $tenantId, array $fields, ?string $by): array
    {
        if (!Tenant::find($tenantId)) json_error('Company not found', 404);
        $map = ['plan' => 'plan', 'trial_days' => 'trial_days', 'starts_at' => 'starts_at',
                'expires_at' => 'expires_at', 'client_name' => 'company_name', 'notes' => 'notes',
                'plan_id' => 'plan_id'];
        $set = [];
        $binds = [];
        foreach ($map as $k => $col) {
            if (!array_key_exists($k, $fields)) continue;
            if ($k === 'plan' && !in_array($fields[$k], self::PLANS, true)) {
                json_error('Invalid plan', 400);
            }
            $set[] = "`$col` = ?";
            $binds[] = $fields[$k];
        }
        if (!$set) json_error('Nothing to update', 400);
        $set[] = '`updated_by` = ?';
        $binds[] = $by;
        $set[] = '`updated_at` = ?';
        $binds[] = date('Y-m-d H:i:s');
        $binds[] = $tenantId;

        Tenant::master()->prepare('UPDATE tenants SET ' . implode(', ', $set) . ' WHERE id = ?')->execute($binds);
        return self::status(Tenant::find($tenantId));
    }

    /** True when this profile is the Super Admin: flagged, an admin, and in the default company. */
    public static function isSuperadmin(?array $profile): bool
    {
        return Tenant::isDefault()
            && !empty($profile['is_superadmin'])
            && strtolower((string)($profile['role'] ?? '')) === 'admin';
    }
}
