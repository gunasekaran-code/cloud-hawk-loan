<?php
/**
 * The figures the sign-in and landing pages put their name to.
 *
 * Those pages used to state four of them as facts — ₹12 Cr disbursed, 180+
 * field agents, 50k+ receipts, 99.9% uptime — and not one came from anywhere.
 * They were written into the component as strings. The real book at the time
 * was ₹16.98 lakh across 142 loans with one active agent, so the page was
 * overstating the business by about seventy-fold to the borrowers and agents
 * reading it.
 *
 * So the numbers come from the tables now. Two rules shape what is here:
 *
 *  - **Counts, not money.** This endpoint answers without a token, because the
 *    pages that ask are the ones you see before signing in. A count of
 *    customers or receipts is ordinary; the rupee value of the loan book is a
 *    business figure, and a figure that answers to nobody is not one to hand
 *    out at the door.
 *  - **No invented floor.** Whatever the tables say is what goes out, exact.
 *    The caller decides how to show a nought; it is not rounded up here into
 *    something that reads better.
 */
class StatsController extends Controller
{
    public function handle(): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'GET') {
            json_error('Method not allowed', 405);
        }

        // Unauthenticated and therefore worth asking twice a second. Three
        // COUNT(*)s are cheap, but there is no reason for a brand panel to ask
        // again inside the minute.
        header('Cache-Control: public, max-age=60');

        $pdo = Database::pdo();
        $count = function (string $sql) use ($pdo): int {
            try {
                return (int)$pdo->query($sql)->fetchColumn();
            } catch (\Throwable $e) {
                // A missing table must not take the sign-in page down with it.
                return 0;
            }
        };

        json_out([
            'customers' => $count('SELECT COUNT(*) FROM customers WHERE delflag = 0'),
            'loans'     => $count('SELECT COUNT(*) FROM loans WHERE delflag = 0'),
            'receipts'  => $count('SELECT COUNT(*) FROM collections WHERE delflag = 0'),
        ]);
    }
}
