<?php
// ============================================================
//  EMI email reminders, every company — run from cron.
//
//  Sends the day-before and due-day emails (Reminder::emailRun). Safe to run
//  as often as you like: each email is logged once per loan + instalment +
//  stage, and nothing goes out before Settings ▸ Reminder Time.
//
//  cPanel ▸ Cron Jobs, once an hour:
//    0 * * * * /usr/local/bin/php /home/USER/public_html/backend/cron_reminders.php >/dev/null 2>&1
//
//  XAMPP on Windows ▸ Task Scheduler, hourly:
//    D:\xampp\php\php.exe D:\xampp\htdocs\Finvexa\backend\cron_reminders.php
//
//  The app also triggers the same run while an admin or agent has it open,
//  so cron is the guarantee for days nobody logs in, not the only path.
// ============================================================

if (PHP_SAPI !== 'cli') {
    http_response_code(403);
    exit("CLI only\n");
}

require_once __DIR__ . '/bootstrap.php';

$force = in_array('--force', $argv ?? [], true);

foreach (Tenant::all() as $t) {
    if (!Tenant::set($t['id'])) continue;
    try {
        $res = Reminder::emailRun($force);
        $line = sprintf(
            '[%s] %s: sent %d, failed %d, skipped %d%s',
            (new DateTime('now', new DateTimeZone('Asia/Kolkata')))->format('Y-m-d H:i'),
            $t['company_name'] ?? $t['id'],
            $res['sent'], $res['failed'], $res['skipped'],
            isset($res['reason']) ? " ({$res['reason']})" : ''
        );
        if (!empty($res['no_email'])) {
            $line .= ' | no email on file: ' . implode(', ', $res['no_email']);
        }
        echo $line, "\n";
    } catch (\Throwable $e) {
        echo "{$t['id']}: ERROR ", $e->getMessage(), "\n";
        error_log("cron_reminders {$t['id']}: " . $e->getMessage());
    }
}
