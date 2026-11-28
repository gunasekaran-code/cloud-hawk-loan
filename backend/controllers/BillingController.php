<?php
// Subscription & plan payments. Works while the company is locked, so an
// expired company's admin can still see the plans and pay.
//
// Company admin:
//   GET  ?action=overview  → license status, plans, where to pay, own payments
//   POST ?action=submit    {plan_id, method, reference, proof?, note?}
// Super Admin:
//   GET  ?action=payments          → every payment (no screenshots)
//   GET  ?action=proof&id=         → one payment's screenshot
//   POST ?action=approve  {id}
//   POST ?action=reject   {id, reason}
//   GET  ?action=settings / POST ?action=settings {upi_id, payee_name, qr_image, bank_*, instructions}

class BillingController extends Controller
{
    protected bool $licenseExempt = true;

    public function handle(): void
    {
        $claims = $this->requireAuth();
        $method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
        $action = $_GET['action'] ?? '';
        $super  = !empty($claims['is_superadmin']);
        $by     = $claims['sub'] ?? null;

        if (in_array($action, ['payments', 'proof', 'approve', 'reject', 'settings'], true)) {
            if (!$super) json_error('Super Admin access required', 403);
            match (true) {
                $action === 'payments' => json_out(Billing::all()),
                $action === 'proof'    => json_out(['proof' => Billing::proof((int)($_GET['id'] ?? 0))]),
                $action === 'approve' && $method === 'POST'
                    => json_out(Billing::approve((int)($this->body()['id'] ?? 0), $by)),
                $action === 'reject' && $method === 'POST'
                    => (function () use ($by) {
                        $b = $this->body();
                        Billing::reject((int)($b['id'] ?? 0), (string)($b['reason'] ?? ''), $by);
                        json_out(['rejected' => true]);
                    })(),
                $action === 'settings' && $method === 'POST' => json_out(Billing::saveSettings($this->body())),
                $action === 'settings' => json_out(Billing::settings()),
                default => json_error('Method not allowed', 405),
            };
        }

        // Company side: only that company's admins pay. The Super Admin's own
        // company never needs a plan.
        if (($claims['role'] ?? '') !== 'admin') json_error('Only your company admin can manage the subscription', 403);
        $tenant = Tenant::current();

        if ($action === 'overview' && $method === 'GET') {
            json_out([
                'license'  => License::status(),
                'plans'    => array_values(array_filter(Plan::all(), fn ($p) => $p['is_active'])),
                'pay_to'   => Billing::settings(),
                'payments' => Billing::forTenant($tenant['id']),
                'company'  => $tenant['company_name'] ?? null,
            ]);
        }
        if ($action === 'submit' && $method === 'POST') {
            if (Tenant::isDefault()) json_error("CloudHawk's own company does not need a plan", 400);
            $profile = Profile::firstRaw(' WHERE id = ?', [$by]) ?? [];
            json_out(Billing::submit($tenant, $profile, $this->body()), 201);
        }
        json_error('Unknown action', 404);
    }
}
