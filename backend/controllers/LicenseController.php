<?php
// Trial / license management.
//   GET                          → the signed-in company's status (works while locked)
//   GET  ?action=companies       → Super Admin: every company + pending sign-ups
//   POST ?action=start_trial  {tenant_id, days}            → restart the trial from now
//   POST ?action=extend       {tenant_id, days}            → add days to the end date
//   POST ?action=activate     {tenant_id, expires_at|null} → full version (null = no end)
//   POST ?action=suspend      {tenant_id}                  → lock that company now
//   POST ?action=save         {tenant_id, client_name, notes}
//   POST ?action=update_company {tenant_id, company_name, owner_*, notes, plan?, plan_id?, expires_at?}
//   POST ?action=delete_company {tenant_id, confirm: <company name>}  → drops its database
//   POST ?action=assign_plan  {tenant_id, plan_id, from: 'now'|'end'}
//   GET  ?action=plans                          → plan catalogue
//   POST ?action=plan_save    {id?, name, price, duration_days, description, is_active}
//   POST ?action=plan_delete  {id}

class LicenseController extends Controller
{
    protected bool $licenseExempt = true;

    public function handle(): void
    {
        $claims = $this->requireAuth();
        $method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
        $action = $_GET['action'] ?? '';

        if ($method === 'GET' && $action === '') {
            $planId = (int)(Tenant::current()['plan_id'] ?? 0);
            $plan = $planId > 0 ? Plan::find($planId) : null;
            json_out(License::status() + [
                'plan_name'        => $plan['name'] ?? null,
                'plan_description' => $plan['description'] ?? null,
                // requireAuth() never locks the Super Admin out, so the app
                // must not either.
                'exempt'           => !empty($claims['is_superadmin']),
                'brand'            => Tenant::brand(),
            ]);
        }
        if ($method === 'GET' && $action === 'brand') {
            json_out(Tenant::brand(true));
        }
        if (empty($claims['is_superadmin'])) {
            json_error('Super Admin access required', 403);
        }
        if ($method === 'GET' && $action === 'companies') {
            $this->companies();
        }
        if ($method === 'GET' && $action === 'plans') {
            json_out(Plan::all());
        }
        if ($method !== 'POST') {
            json_error('Method not allowed', 405);
        }

        $b  = $this->body();
        $by = $claims['sub'] ?? null;

        // ---- plan catalogue ----
        if ($action === 'plan_save') {
            $id = Plan::save($b);
            json_out(Plan::find($id));
        }
        if ($action === 'plan_delete') {
            Plan::delete((int)($b['id'] ?? 0));
            json_out(['deleted' => true]);
        }

        // ---- one company ----
        $tid = (string)($b['tenant_id'] ?? '');
        $t   = $tid !== '' ? Tenant::find($tid) : null;
        if (!$t) json_error('Company not found', 404);
        if ($tid === Tenant::DEFAULT_ID && !in_array($action, ['save', 'update_company'], true)) {
            json_error("CloudHawk's own company is always active and cannot be changed or deleted.", 400);
        }

        switch ($action) {
            case 'assign_plan':
                $plan = Plan::find((int)($b['plan_id'] ?? 0));
                if (!$plan) json_error('Plan not found', 404);
                $days = (int)$plan['duration_days'];
                $s = License::status($t);
                // "Renew" stacks onto a still-running paid period; otherwise the
                // plan starts today.
                $fromEnd = ($b['from'] ?? 'now') === 'end' && !empty($s['expires_at']) && strtotime($s['expires_at']) > time();
                $base = $fromEnd ? strtotime($s['expires_at']) : time();
                json_out(License::update($tid, [
                    'plan'       => 'active',
                    'plan_id'    => (int)$plan['id'],
                    'starts_at'  => $fromEnd ? $s['starts_at'] : date('Y-m-d H:i:s'),
                    'expires_at' => $days > 0 ? date('Y-m-d H:i:s', strtotime("+$days days", $base)) : null,
                ], $by));

            case 'update_company':
                $this->updateCompany($t, $b, $by);

            case 'delete_company':
                if (trim((string)($b['confirm'] ?? '')) !== $t['company_name']) {
                    json_error('Type the company name exactly to confirm deletion.', 400);
                }
                try {
                    Tenant::remove($tid);
                } catch (\Throwable $e) {
                    error_log("Delete company $tid failed: " . $e->getMessage());
                    json_error('Could not delete this company: ' . safe_db_message($e), 500);
                }
                json_out(['deleted' => true]);

            case 'start_trial':
                $days = self::days($b);
                json_out(License::update($tid, [
                    'plan'       => 'trial',
                    'plan_id'    => null,
                    'trial_days' => $days,
                    'starts_at'  => date('Y-m-d H:i:s'),
                    'expires_at' => date('Y-m-d H:i:s', strtotime("+$days days")),
                ], $by));

            case 'extend':
                $days = self::days($b);
                $s = License::status($t);
                // From the current end date if it is still ahead, otherwise from
                // now — extending an expired trial by 7 days gives 7 usable days.
                $base = (!empty($s['expires_at']) && strtotime($s['expires_at']) > time())
                    ? strtotime($s['expires_at']) : time();
                $fields = ['expires_at' => date('Y-m-d H:i:s', strtotime("+$days days", $base))];
                if ($s['plan'] === 'suspended') $fields['plan'] = 'trial';
                json_out(License::update($tid, $fields, $by));

            case 'activate':
                $until = $b['expires_at'] ?? null;
                if ($until !== null && $until !== '') {
                    $ts = strtotime((string)$until);
                    if ($ts === false) json_error('Invalid end date', 400);
                    $until = date('Y-m-d 23:59:59', $ts);
                } else {
                    $until = null;
                }
                json_out(License::update($tid, ['plan' => 'active', 'expires_at' => $until], $by));

            case 'suspend':
                json_out(License::update($tid, ['plan' => 'suspended'], $by));

            case 'save':
                $fields = [];
                if (array_key_exists('client_name', $b)) {
                    $v = trim((string)$b['client_name']);
                    if ($v === '') json_error('Company name cannot be empty', 400);
                    $fields['client_name'] = $v;
                }
                if (array_key_exists('notes', $b)) {
                    $v = trim((string)$b['notes']);
                    $fields['notes'] = $v === '' ? null : $v;
                }
                json_out(License::update($tid, $fields, $by));

            default:
                json_error('Unknown action', 404);
        }
    }

    /**
     * Edit a company: name, owner contact details, notes, and — not for
     * CloudHawk's own — its plan status and end date set by hand.
     */
    private function updateCompany(array $t, array $b, ?string $by): void
    {
        $fields = [];
        foreach (['company_name', 'owner_name', 'owner_email', 'owner_mobile', 'notes'] as $k) {
            if (!array_key_exists($k, $b)) continue;
            $v = trim((string)$b[$k]);
            $fields[$k] = $v === '' ? null : $v;
        }
        if (array_key_exists('company_name', $fields) && !$fields['company_name']) {
            json_error('Company name cannot be empty', 400);
        }
        if (!empty($fields['owner_email']) && !filter_var($fields['owner_email'], FILTER_VALIDATE_EMAIL)) {
            json_error('Enter a valid owner email', 400);
        }
        if (array_key_exists('owner_mobile', $fields) && $fields['owner_mobile'] !== null) {
            $fields['owner_mobile'] = preg_replace('/[^\d+]/', '', $fields['owner_mobile']);
        }
        Tenant::updateDetails($t['id'], $fields, $by);

        if ($t['id'] !== Tenant::DEFAULT_ID && (array_key_exists('plan', $b) || array_key_exists('expires_at', $b))) {
            $lic = [];
            if (array_key_exists('plan', $b)) {
                $lic['plan'] = (string)$b['plan'];
            }
            if (array_key_exists('plan_id', $b)) {
                $pid = (int)$b['plan_id'];
                if ($pid > 0 && !Plan::find($pid)) json_error('Plan not found', 404);
                $lic['plan_id'] = $pid > 0 ? $pid : null;
            }
            if (array_key_exists('expires_at', $b)) {
                $e = $b['expires_at'];
                if ($e === null || $e === '') {
                    $lic['expires_at'] = null;
                } else {
                    $ts = strtotime((string)$e);
                    if ($ts === false) json_error('Invalid end date', 400);
                    $lic['expires_at'] = date('Y-m-d 23:59:59', $ts);
                }
            }
            if (($lic['plan'] ?? $t['plan']) === 'trial' && array_key_exists('expires_at', $lic) && $lic['expires_at'] === null) {
                json_error('A free trial needs an end date', 400);
            }
            if ($lic) License::update($t['id'], $lic, $by);
        }
        json_out(License::status(Tenant::find($t['id'])));
    }

    /** Every company with its live trial state and a few counts from its own database. */
    private function companies(): void
    {
        $master = Tenant::master();
        $planNames = [];
        foreach (Plan::all() as $p) $planNames[$p['id']] = $p['name'];
        $out = [];
        foreach (Tenant::all() as $t) {
            $db = '`' . str_replace('`', '', $t['db_name']) . '`';
            // A company kept inside the shared database has its tables under a prefix.
            $px = preg_replace('/[^a-z0-9_]/', '', (string)($t['table_prefix'] ?? ''));
            $counts = ['users' => null, 'customers' => null, 'loans' => null];
            try {
                $row = $master->query("SELECT
                    (SELECT COUNT(*) FROM $db.`{$px}profiles`  WHERE COALESCE(delflag,0) = 0) AS users,
                    (SELECT COUNT(*) FROM $db.`{$px}customers` WHERE COALESCE(delflag,0) = 0) AS customers,
                    (SELECT COUNT(*) FROM $db.`{$px}loans`     WHERE COALESCE(delflag,0) = 0) AS loans")->fetch();
                $counts = array_map('intval', $row);
            } catch (\Throwable $e) {
                // A company whose database is missing still has to be listed.
            }
            $out[] = License::status($t) + [
                'id'           => $t['id'],
                'company_name' => $t['company_name'],
                'owner_name'   => $t['owner_name'],
                'owner_email'  => $t['owner_email'],
                'owner_mobile' => $t['owner_mobile'],
                'created_at'   => $t['created_at'],
                'is_default'   => $t['id'] === Tenant::DEFAULT_ID,
                'plan_id'      => $t['plan_id'] !== null ? (int)$t['plan_id'] : null,
                'plan_name'    => $t['plan_id'] !== null ? ($planNames[(int)$t['plan_id']] ?? null) : null,
            ] + $counts;
        }
        json_out([
            'companies' => $out,
            'pending'   => Registration::allPending(),
            'plans'     => Plan::all(),
            'server_time' => date('Y-m-d H:i:s'),
        ]);
    }

    private static function days(array $b): int
    {
        $days = (int)($b['days'] ?? 0);
        if ($days < 1 || $days > 3650) json_error('Days must be between 1 and 3650', 400);
        return $days;
    }
}
