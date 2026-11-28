<?php
// Payment reminders — a computed view driven by Settings ▸ Payment Reminders.
//   GET  → EMIs due within the configured window (+ overdue), for any authed user.
//   POST → dispatch reminder notifications to customers (admin/agent only).

class ReminderController extends Controller
{
    public function handle(): void
    {
        $claims = $this->requireAuth();
        $role   = $claims['role'] ?? '';
        $method = $_SERVER['REQUEST_METHOD'] ?? 'GET';

        $settings = Setting::current();
        $days     = (int)($settings['reminder_days'] ?? 3);

        $action = $_GET['action'] ?? '';

        // Email reminders (day before + due day). `email_run` is what the app
        // calls in the background while an admin or agent has it open; it is
        // a no-op once today's emails are out. `force` skips the reminder_time
        // wait — the Settings "Send now" button, admin only.
        if ($action === 'email_run' && $method === 'POST') {
            if ($role !== 'admin' && $role !== 'agent') {
                json_error('Only admins or agents can run reminders', 403);
            }
            $force = !empty($_GET['force']) && $role === 'admin';
            json_out(['ok' => true] + Reminder::emailRun($force));
        }
        if ($action === 'email_log' && $method === 'GET') {
            if ($role !== 'admin') json_error('Only admins can view the reminder log', 403);
            json_out([
                'smtp_configured' => Mailer::configured(),
                'items'           => Reminder::emailLog((int)($_GET['limit'] ?? 50)),
            ]);
        }

        switch ($method) {
            case 'GET':
                json_out([
                    'auto_reminders_enabled' => (bool)($settings['auto_reminders_enabled'] ?? true),
                    'reminder_days'          => $days,
                    'reminder_time'          => $settings['reminder_time'] ?? '09:00',
                    'items'                  => Reminder::due($days),
                ]);
                break;
            case 'POST':
                if ($role !== 'admin' && $role !== 'agent') {
                    json_error('Only admins or agents can dispatch reminders', 403);
                }
                json_out(['ok' => true] + Reminder::dispatch($settings));
                break;
            default:
                json_error('Method not allowed', 405);
        }
    }
}
