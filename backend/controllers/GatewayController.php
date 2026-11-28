<?php
// The company's own online payments (see core/Gateway.php).
//   GET  ?action=settings  → admin: full details; anyone else: what to pay to
//   POST ?action=settings  → admin: save UPI / QR / bank details
//   GET  ?action=my        → customer: pay-to details, open loans, own payments
//   POST ?action=submit    → customer: {loan_id, amount, method, reference, proof, note?}
//   GET  ?action=requests  → admin: every online payment (no screenshots)
//   GET  ?action=proof&id= → admin: one screenshot
//   POST ?action=approve   → admin: {id}   records the collection
//   POST ?action=reject    → admin: {id, reason}

class GatewayController extends Controller
{
    public function handle(): void
    {
        $claims = $this->requireAuth();
        $role   = $claims['role'] ?? '';
        $method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
        $action = $_GET['action'] ?? '';
        $admin  = $role === 'admin';

        switch ($action) {
            case 'settings':
                if ($method === 'POST') {
                    if (!$admin) json_error('Only an admin can change payment details', 403);
                    json_out(Gateway::saveSettings($this->body()));
                }
                json_out(Gateway::settings());

            case 'my':
                if ($role !== 'customer') json_error('Only customers pay online', 403);
                $profile = Profile::firstRaw(' WHERE id = ?', [$claims['sub']]) ?? [];
                $s = Gateway::settings();
                json_out([
                    'pay_to'   => $s,
                    'enabled'  => PaymentDetails::usable($s),
                    'company'  => Setting::current()['company_name'] ?? null,
                    'loans'    => Gateway::customerLoans($profile),
                    'payments' => Gateway::forProfile($claims['sub']),
                ]);

            case 'submit':
                if ($role !== 'customer' || $method !== 'POST') json_error('Only customers pay online', 403);
                $profile = Profile::firstRaw(' WHERE id = ?', [$claims['sub']]) ?? [];
                json_out(Gateway::submit($profile, $this->body()), 201);

            case 'requests':
                if (!$admin) json_error('Admin access required', 403);
                json_out(Gateway::all());

            case 'proof':
                if (!$admin) json_error('Admin access required', 403);
                json_out(['proof' => Gateway::proof((string)($_GET['id'] ?? ''))]);

            case 'approve':
                if (!$admin || $method !== 'POST') json_error('Admin access required', 403);
                json_out(Gateway::approve((string)($this->body()['id'] ?? ''), $claims));

            case 'reject':
                if (!$admin || $method !== 'POST') json_error('Admin access required', 403);
                $b = $this->body();
                Gateway::reject((string)($b['id'] ?? ''), (string)($b['reason'] ?? ''), $claims);
                json_out(['rejected' => true]);

            default:
                json_error('Unknown action', 404);
        }
    }
}
