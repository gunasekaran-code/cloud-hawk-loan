<?php
// Overdue accounts — a computed view over loans + repayment_schedule.
//   GET  → reconcile, then return the live overdue list.
//   POST → force a reconcile only.
// An admin sees every account, an agent the loans assigned to them, a
// customer their own. Writes here only touch derived figures: loan and
// instalment status, and the date-dependent numbers LoanRecalc owns.

class OverdueController extends Controller
{
    public function handle(): void
    {
        $claims = $this->requireAuth();
        $role   = strtolower(trim((string)($claims['role'] ?? '')));
        $method = $_SERVER['REQUEST_METHOD'] ?? 'GET';

        // Whose book this request may see and reconcile. An agent is scoped
        // by the loans assigned to them, a customer by the loans that are
        // theirs, an admin by nothing.
        //
        // A customer had no scope at all, and `accounts(null)` means *every*
        // account — so a signed-in borrower asking this endpoint was handed
        // the whole overdue book: names, mobiles, addresses, loan numbers and
        // balances. Scoping it is the fix; the dashboard needing the reconcile
        // is only what brought it to light.
        $agentScope    = $role === 'agent' ? ($claims['sub'] ?? null) : null;
        $customerScope = $role === 'customer' ? $this->customerScope($claims) : null;
        if ($role === 'customer' && !$customerScope) {
            // A customer login with no customer record behind it owns no
            // loans, so the honest answer is an empty list — not everyone's.
            if ($method === 'GET') { json_out([]); }
            json_out(['ok' => true, 'loans_updated' => 0]);
        }

        try {
            switch ($method) {
                case 'GET':
                    // Keep loan statuses current so time-based overdues appear live.
                    try {
                        Overdue::recompute($customerScope);
                    } catch (Throwable $e) {
                        error_log('Overdue::recompute warning: ' . $e->getMessage());
                    }
                    json_out(Overdue::accounts($agentScope, $customerScope));
                    break;
                case 'POST':
                    // A customer may reconcile their own book and nothing
                    // else. Their dashboard is built from the same
                    // date-dependent figures as the agent's route — which
                    // instalments are past due, what fee stands against them —
                    // and reads them through `loan_id=in.(…)`, so the
                    // sync-on-read that handles a single loan never fires.
                    // Without this, a customer could be three weeks behind and
                    // see Overdue 0 on their own status bar.
                    if ($role !== 'admin' && $role !== 'agent' && $role !== 'customer') {
                        json_error('Not allowed to recompute overdues', 403);
                    }
                    $changed = Overdue::recompute($customerScope);
                    json_out(['ok' => true, 'loans_updated' => $changed]);
                    break;
                default:
                    json_error('Method not allowed', 405);
            }
        } catch (Throwable $e) {
            error_log('OverdueController error: ' . $e->getMessage());
            json_error('Failed to load overdue accounts: ' . safe_db_message($e), 500);
        }
    }

    /**
     * The customer record behind a customer login, read from the profile
     * rather than taken from the request. Nothing the browser sends decides
     * whose loans these are.
     */
    private function customerScope(array $claims): ?string
    {
        $sub = $claims['sub'] ?? null;
        if (!$sub) return null;
        $p = Profile::firstRaw(' WHERE id = ?', [$sub]);
        $cid = $p['customer_id'] ?? null;
        return is_string($cid) && $cid !== '' ? $cid : null;
    }
}
