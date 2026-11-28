<?php
// Public sign-up for new companies. No token needed.
//   POST ?action=start   {company_name, full_name, email, mobile, password}
//        → emails a 6-digit code to the address
//   POST ?action=resend  {email}        → a fresh code (60 s apart)
//   POST ?action=verify  {email, code}  → creates the company (own database,
//        first admin = this person, 7-day trial) and alerts the Super Admin.
//        The person then signs in normally with their email and password.

class RegistrationController extends Controller
{
    protected bool $licenseExempt = true;

    public function handle(): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
            json_error('Method not allowed', 405);
        }
        if (!config('allow_signup')) {
            json_error('New company sign-up is not available. Please contact NambikkaiFin By CloudHawk.', 403);
        }
        match ($_GET['action'] ?? '') {
            'start'  => $this->start(),
            'resend' => $this->resend(),
            'verify' => $this->verify(),
            default  => json_error('Unknown action', 404),
        };
    }

    private static function clean($v): string
    {
        return trim(preg_replace('/\s+/', ' ', (string)$v));
    }

    private function start(): void
    {
        $b = $this->body();
        $company  = self::clean($b['company_name'] ?? '');
        $name     = self::clean($b['full_name'] ?? '');
        $email    = strtolower(trim((string)($b['email'] ?? '')));
        $mobile   = preg_replace('/\D+/', '', (string)($b['mobile'] ?? ''));
        $password = (string)($b['password'] ?? '');

        if (mb_strlen($company) < 2)  json_error('Company name is required', 400);
        if (mb_strlen($name) < 2)     json_error('Your name is required', 400);
        if (!filter_var($email, FILTER_VALIDATE_EMAIL)) json_error('Enter a valid email address', 400);
        if (strlen($mobile) < 10 || strlen($mobile) > 15) json_error('Enter a valid mobile number', 400);
        if (strlen($password) < 6)    json_error('Password must be at least 6 characters', 400);

        // One account per email across every company, so sign-in is never ambiguous.
        $taken = Tenant::master()->prepare('SELECT 1 FROM tenants WHERE LOWER(owner_email) = ?');
        $taken->execute([$email]);
        if ($taken->fetchColumn() || Tenant::locate(fn () => Profile::findByEmail($email))) {
            json_error('An account with this email already exists. Please sign in instead.', 409);
        }

        $existing = Registration::find($email);
        if ($existing && time() - strtotime($existing['last_sent_at']) < Registration::RESEND_AFTER) {
            json_error('A code was just sent. Please wait a minute before trying again.', 429);
        }

        $code = Registration::save([
            'email'         => $email,
            'company_name'  => $company,
            'full_name'     => $name,
            'mobile'        => $mobile,
            'password_hash' => password_hash($password, PASSWORD_BCRYPT),
        ], false);

        $this->deliver($email, $name, $code, $company);
    }

    private function resend(): void
    {
        $email = strtolower(trim((string)($this->body()['email'] ?? '')));
        $reg = Registration::find($email);
        if (!$reg) json_error('No pending sign-up for this email. Please register again.', 404);
        $wait = Registration::RESEND_AFTER - (time() - strtotime($reg['last_sent_at']));
        if ($wait > 0) json_error("Please wait {$wait} seconds before asking for a new code.", 429);
        if ((int)$reg['send_count'] >= Registration::MAX_SENDS) {
            Registration::delete($email);
            json_error('Too many codes requested. Please register again.', 429);
        }
        $code = Registration::save(['email' => $email], true);
        $this->deliver($email, $reg['full_name'], $code, $reg['company_name']);
    }

    private function deliver(string $email, string $name, string $code, string $company): void
    {
        $sent = Registration::sendCode($email, $name, $code, $company);
        $out = [
            'sent'      => $sent,
            'email'     => $email,
            'expires_in'=> Registration::CODE_TTL,
            'resend_in' => Registration::RESEND_AFTER,
        ];
        if (!$sent) {
            if (!config('app_debug')) {
                error_log("Registration code for $email could not be emailed (SMTP not configured or failed).");
                json_error('We could not send the verification email right now. Please try again shortly.', 502);
            }
            // Local XAMPP without SMTP: show the code so sign-up can be tested.
            $out['dev_code'] = $code;
        }
        json_out($out);
    }

    private function verify(): void
    {
        $b = $this->body();
        $email = strtolower(trim((string)($b['email'] ?? '')));
        $code  = preg_replace('/\D+/', '', (string)($b['code'] ?? ''));

        $reg = Registration::find($email);
        if (!$reg) json_error('No pending sign-up for this email. Please register again.', 404);
        if ((int)$reg['attempts'] >= Registration::MAX_ATTEMPTS) {
            json_error('Too many wrong codes. Tap "Resend code" for a new one.', 429);
        }
        if (strtotime($reg['code_expires']) < time()) {
            json_error('This code has expired. Tap "Resend code" for a new one.', 410);
        }
        if (strlen($code) !== 6 || !password_verify($code, $reg['code_hash'])) {
            Registration::bumpAttempts($email);
            $left = Registration::MAX_ATTEMPTS - (int)$reg['attempts'] - 1;
            json_error($left > 0 ? "Incorrect code. $left attempt(s) left." : 'Too many wrong codes. Tap "Resend code" for a new one.', 400);
        }

        // Claim the sign-up first so a double-tap cannot create two companies.
        if (!Registration::delete($email)) {
            json_error('This sign-up was already completed. Please sign in.', 409);
        }
        try {
            $tenant = Tenant::provision($reg, max(1, (int)config('trial_days')));
        } catch (\Throwable $e) {
            Registration::restore($reg);
            error_log('Company provisioning failed for ' . $email . ': ' . $e->getMessage());
            json_error('We could not set up your account right now. Please try again in a moment.', 500);
        }

        Registration::notifySuperadmins($tenant);

        json_out([
            'verified' => true,
            'email'    => $email,
            'company'  => $tenant['company_name'],
            'license'  => License::status($tenant),
        ], 201);
    }
}
