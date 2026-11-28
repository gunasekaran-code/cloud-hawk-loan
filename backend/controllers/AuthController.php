<?php
// Handles login (email/password -> JWT) and the current-user lookup.

class AuthController extends Controller
{
    // Sign-in and `me` must work after the trial ends: the app needs them to
    // show the expired screen, and a Super Admin needs them to renew.
    protected bool $licenseExempt = true;

    public function handle(string $action): void
    {
        match ($action) {
            'login'          => $this->login(),
            'me'             => $this->me(),
            'update_profile' => $this->updateProfile(),
            'request_otp'    => $this->requestOtp(),
            'verify_otp'     => $this->verifyOtp(),
            'reset_password' => $this->resetPassword(),
            default          => json_error('Unknown action', 404),
        };
    }

    private static function clean($v): ?string
    {
        $v = is_string($v) ? trim($v) : '';
        return $v === '' ? null : $v;
    }

    /**
     * Self-service update of the authenticated user's own profile row.
     * Allows editing contact/KYC fields and (with the current password) the
     * email and password. Never lets a user change their own role or status.
     */
    private function updateProfile(): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
            json_error('Method not allowed', 405);
        }
        $claims = $this->requireAuth();
        $id = $claims['sub'] ?? '';
        $current = Profile::firstRaw(' WHERE id = ?', [$id]);
        if (!$current) json_error('User not found', 404);

        $b = $this->body();
        $data = [];

        if (array_key_exists('full_name', $b)) {
            $fn = self::clean($b['full_name']);
            if (!$fn) json_error('Full name cannot be empty', 400);
            $data['full_name'] = $fn;
        }
        foreach (['mobile', 'avatar_url'] as $f) {
            if (array_key_exists($f, $b)) $data[$f] = self::clean($b[$f]);
        }

        // Address, occupation, Aadhaar and PAN exist on BOTH `profiles` and
        // `customers`, and for a customer only the second copy is real: it is
        // what the admin fills in, what the customer directory and the loan
        // application form draw, and what the office has actually verified.
        // The profile columns were a second copy that nothing filled, so a
        // customer opening My Profile saw four empty boxes beside an admin
        // screen showing their address, Aadhaar and PAN in full.
        //
        // So for a linked customer the customer row is the source of truth and
        // is written first; the profile columns are kept in step behind it so
        // that anything still reading them is not left stale.
        $linkedCustomerId = ($current['role'] ?? '') === 'customer'
            ? (self::clean($current['customer_id'] ?? null))
            : null;

        // Aadhaar and PAN are the business's record of who it lent to, checked
        // against documents held on file. A customer editing their own is not
        // a correction, it is a different person — so this route does not
        // accept them for a linked customer, and My Profile shows them
        // read-only. An admin changes them on the customer record.
        $selfEditable = $linkedCustomerId ? ['address', 'occupation'] : ['address', 'occupation', 'aadhaar', 'pan'];
        foreach ($selfEditable as $f) {
            if (array_key_exists($f, $b)) $data[$f] = self::clean($b[$f]);
        }

        if ($linkedCustomerId) {
            $onCustomer = [];
            foreach (['address', 'occupation'] as $f) {
                if (array_key_exists($f, $b)) $onCustomer[$f] = self::clean($b[$f]);
            }
            if (array_key_exists('full_name', $b) && isset($data['full_name'])) {
                $onCustomer['full_name'] = $data['full_name'];
            }
            if (array_key_exists('mobile', $b)) $onCustomer['mobile'] = $data['mobile'] ?? null;
            if ($onCustomer) {
                Customer::updateWhere($onCustomer, ' WHERE id = ?', [$linkedCustomerId]);
            }
        }

        // Email or password changes require verifying the current password.
        $wantsEmail = array_key_exists('email', $b)
            && strtolower((string)(self::clean($b['email']) ?? '')) !== strtolower((string)($current['email'] ?? ''));
        $wantsPassword = !empty($b['new_password']);

        if ($wantsEmail || $wantsPassword) {
            $currentPassword = (string)($b['current_password'] ?? '');
            if ($currentPassword === '' || !$current['password_hash']
                || !password_verify($currentPassword, $current['password_hash'])) {
                json_error('Your current password is incorrect', 403);
            }
        }

        if ($wantsEmail) {
            $email = strtolower((string)(self::clean($b['email']) ?? ''));
            if (!$email || !filter_var($email, FILTER_VALIDATE_EMAIL)) json_error('A valid email is required', 400);
            $held = Profile::emailStatus($email, $id);
            if ($held !== 'free') json_error(Profile::emailTakenMessage($held), 409);
            $data['email'] = $email;
        }
        if ($wantsPassword) {
            if (strlen((string)$b['new_password']) < 6) json_error('New password must be at least 6 characters', 400);
            $data['password_hash'] = password_hash((string)$b['new_password'], PASSWORD_BCRYPT);
        }

        if (!$data) {
            // A request carrying only Aadhaar or PAN from a linked customer
            // arrives here with everything stripped out, and "Nothing to
            // update" is a confusing thing to be told when you just typed
            // something. Say what actually happened.
            $refused = $linkedCustomerId
                && (array_key_exists('aadhaar', $b) || array_key_exists('pan', $b));
            json_error(
                $refused
                    ? 'Aadhaar and PAN are held on your file by NambikkaiFin By CloudHawk. Ask your agent or the office to change them.'
                    : 'Nothing to update',
                $refused ? 403 : 400
            );
        }

        $rows = Profile::updateWhere($data, ' WHERE id = ?', [$id]);
        json_out(['profile' => self::withCustomerDetails($rows[0] ?? null)]);
    }

    private function login(): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
            json_error('Method not allowed', 405);
        }
        $body = $this->body();
        $input = trim((string)($body['identifier'] ?? $body['email'] ?? $body['mobile'] ?? ''));
        $password = (string)($body['password'] ?? '');
        if ($input === '' || $password === '') {
            json_error('Mobile number or Email ID and PIN/Password are required', 400);
        }

        // Every company has its own database, so the account is searched for
        // in each; the one whose password matches is the company signed into.
        $user = Tenant::locate(function () use ($input, $password) {
            $u = Profile::findByIdentifier($input);
            return ($u && $u['password_hash'] && password_verify($password, $u['password_hash'])) ? $u : null;
        });
        if (!$user) {
            if (str_contains($input, '@') && Registration::pending($input)) {
                json_error('Please verify your email first. Use "Create account" to get a new verification code.', 403);
            }
            json_error('Invalid mobile number / email or PIN', 401);
        }
        if ($user['status'] === 'inactive') {
            json_error('Your account is inactive. Please contact the administrator.', 403);
        }
        $this->assertNotSoftDeleted($user);

        $token = Jwt::encode([
            'sub'   => $user['id'],
            'email' => $user['email'],
            'role'  => $user['role'],
            'tid'   => Tenant::id(),
        ]);
        unset($user['password_hash']);
        json_out([
            'token'   => $token,
            'user'    => ['id' => $user['id'], 'email' => $user['email']],
            // Overlaid here too, not only in `me`. Sign-in is what paints the
            // sidebar first, and a customer whose avatar only arrives with the
            // following `me` sees her initials flash up and then change.
            'profile' => self::withCustomerDetails($user),
            'license' => License::status(),
        ]);
    }

    /**
     * Refuse a login for a soft-deleted account.
     *
     * Two separate rows can be flagged, and both have to be checked:
     *
     *  - the profile itself (delflag = 1), i.e. the login was deleted; and
     *  - for a customer login, the linked `customers` row. Deleting a customer
     *    does not touch their profile, so without this a deleted customer
     *    would keep signing in and seeing a portal built from a record that no
     *    longer appears anywhere else in the app.
     */
    private function assertNotSoftDeleted(array $user): void
    {
        if ((int)($user['delflag'] ?? 0) === 1) {
            json_error(
                'This login has been deleted. Please contact the administrator to create a new account.',
                403
            );
        }

        $role = strtolower(trim((string)($user['role'] ?? '')));
        if ($role !== 'customer' || empty($user['customer_id'])) {
            return;
        }

        $customer = Customer::firstRaw(' WHERE id = ?', [$user['customer_id']]);

        // No linked record at all is the same situation as a deleted one:
        // there is nothing for the portal to show.
        if (!$customer || (int)($customer['delflag'] ?? 0) === 1) {
            json_error(
                'This customer record has been deleted and is no longer active. '
                . 'Please contact the office to create a new customer.',
                403
            );
        }
    }

    /** Find the account for a reset request, verifying email or mobile. */
    private function findResetUser(array $b): array
    {
        $input  = trim((string)($b['identifier'] ?? $b['email'] ?? ''));
        $mobile = preg_replace('/\D+/', '', (string)($b['mobile'] ?? '')); // digits only
        if ($input === '' && $mobile === '') {
            json_error('Mobile number or Email ID is required', 400);
        }
        // Selects the company database the account lives in, for the steps
        // that follow in this request.
        $user = Tenant::locate(function () use ($input, $mobile) {
            $u = $input !== '' ? Profile::findByIdentifier($input) : null;
            if (!$u && $mobile !== '') $u = Profile::findByIdentifier($mobile);
            return $u;
        });
        if (!$user) {
            json_error('No account matches that mobile number or email ID', 404);
        }
        if (($user['status'] ?? '') === 'inactive') {
            json_error('Your account is inactive. Please contact the administrator.', 403);
        }
        return $user;
    }

    /**
     * Step 1 of reset (of three — the code is checked at `verify_otp` and the
     * password set at `reset_password`): verify email + mobile, generate a
     * 6-digit OTP, store it
     * (hashed, 5-minute expiry) and "send" it. No SMTP/SMS provider is wired,
     * so the code is returned in `demo_otp` for on-screen display; in production
     * that field would be removed and the code delivered by SMS/email instead.
     */
    private function requestOtp(): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
            json_error('Method not allowed', 405);
        }
        $user = $this->findResetUser($this->body());

        // A new code starts the whole walk again: the attempt count goes back
        // to zero, and any token a previous code earned stops working — one
        // verification cannot be carried over to a code it never checked.
        $otp = str_pad((string)random_int(0, 999999), 6, '0', STR_PAD_LEFT);
        Profile::updateWhere(
            [
                'reset_otp_hash'      => password_hash($otp, PASSWORD_BCRYPT),
                'reset_otp_expires'   => date('Y-m-d H:i:s', time() + 300),
                'reset_otp_attempts'  => 0,
                'reset_token_hash'    => null,
                'reset_token_expires' => null,
            ],
            ' WHERE id = ?',
            [$user['id']],
        );

        // Deliver the OTP over any configured channel (email / SMS).
        $emailConfigured = Mailer::configured();
        $smsConfigured   = Sms::configured();
        $demo            = !$emailConfigured && !$smsConfigured;

        $name = $user['full_name'] ?: 'there';
        $subject = "$otp is your NambikkaiFin password reset code";
        $body = "Hi $name,\n\n"
              . "Your NambikkaiFin By CloudHawk password reset OTP is: $otp\n\n"
              . "This code expires in 5 minutes. If you didn't request this, you can ignore this message.\n\n"
              . "— NambikkaiFin By CloudHawk";
        $html = self::otpEmailHtml($name, $otp);

        $emailSent = $emailConfigured && !empty($user['email']) ? Mailer::send($user['email'], $subject, $body, $html) : false;
        $smsSent   = $smsConfigured   && !empty($user['mobile']) ? Sms::sendOtp((string)$user['mobile'], $otp) : false;

        if (!$demo && !$emailSent && !$smsSent) {
            json_error('We could not send the OTP right now. Please try again shortly.', 502);
        }

        $mobile = (string)($user['mobile'] ?? '');
        $channels = [];
        if ($emailSent) $channels[] = 'email';
        if ($smsSent)   $channels[] = 'sms';

        $resp = [
            'ok'           => true,
            'channels'     => $channels,
            'sent_to'      => self::maskMobile($mobile),
            'email_masked' => self::maskEmail((string)($user['email'] ?? '')),
        ];
        if ($demo) {
            $resp['demo_otp'] = $otp; // DEMO ONLY — shown when no email/SMS provider is configured.
        }
        json_out($resp);
    }

    private static function maskMobile(string $m): string
    {
        $m = preg_replace('/\D+/', '', $m);
        return strlen($m) >= 4 ? str_repeat('•', max(0, strlen($m) - 4)) . substr($m, -4) : $m;
    }

    private static function maskEmail(string $e): string
    {
        if (!str_contains($e, '@')) return $e;
        [$u, $d] = explode('@', $e, 2);
        $head = substr($u, 0, 1);
        return $head . str_repeat('•', max(1, strlen($u) - 1)) . '@' . $d;
    }

    /** The password-reset email, in the same design as every Finvexa email. */
    private static function otpEmailHtml(string $name, string $otp): string
    {
        $first = trim(explode(' ', trim($name))[0] ?? '') ?: 'there';
        return EmailTemplate::layout([
            'eyebrow'   => 'PASSWORD RESET',
            'preheader' => "$otp is your password reset code. It expires in 5 minutes.",
            'title'     => 'Reset your password, ' . $first,
            'intro'     => 'Someone (hopefully you) asked to reset the password for your NambikkaiFin account. '
                         . 'Use this code to choose a new one.',
            'body'      => EmailTemplate::codeBlock($otp, 'Valid for <strong style="color:#ffffff;">5 minutes</strong>')
                         . EmailTemplate::notice(
                               '<strong>Didn\'t ask for this?</strong> Ignore this email — your password stays the same. '
                               . 'Never share this code with anyone, including CloudHawk staff.',
                               'warn'
                           ),
            'footnote'  => 'For your security, the code works once and only for the next 5 minutes.',
        ]);
    }

    /** Wrong tries allowed on one code before it is burnt. */
    private const OTP_MAX_ATTEMPTS = 5;

    /** How long a verified OTP stays good for, in seconds. */
    private const RESET_TOKEN_TTL = 900;

    /** Throw away the outstanding code, whatever state it was in. */
    private static function clearOtp(string $id): void
    {
        Profile::updateWhere(
            [
                'reset_otp_hash'     => null,
                'reset_otp_expires'  => null,
                'reset_otp_attempts' => 0,
            ],
            ' WHERE id = ?',
            [$id],
        );
    }

    /**
     * Step 2 of reset: check the OTP on its own, and hand back a token that
     * says it was checked.
     *
     * The code used to be checked in the same request that set the password,
     * which made them one step — the screen had to ask for both at once, and
     * a borrower reading a code off her phone was typing a new PIN beside it
     * before anything had told her the code was even right. Mistype the code
     * and the password went in the bin with it.
     *
     * The code is spent here. It is cleared on the way past whether or not a
     * password is ever set, and what survives is a single-use token with a
     * window of its own. So the password cannot be set without the code having
     * been checked, and the code cannot be checked twice.
     */
    private function verifyOtp(): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
            json_error('Method not allowed', 405);
        }
        $b = $this->body();
        $user = $this->findResetUser($b);

        $otp = preg_replace('/\D+/', '', (string)($b['otp'] ?? ''));
        if ($otp === '') {
            json_error('Enter the OTP sent to you', 400);
        }

        $hash    = (string)($user['reset_otp_hash'] ?? '');
        $expires = (string)($user['reset_otp_expires'] ?? '');
        if ($hash === '' || $expires === '') {
            json_error('Please request an OTP first', 400);
        }
        if (strtotime($expires) < time()) {
            self::clearOtp($user['id']);
            json_error('That OTP has expired. Please request a new one.', 400);
        }
        if (!password_verify($otp, $hash)) {
            // Six digits inside five minutes are worth guessing at once the
            // code can be tried on an endpoint of its own, so the tries are
            // counted and the fifth one burns the code.
            $tries = (int)($user['reset_otp_attempts'] ?? 0) + 1;
            if ($tries >= self::OTP_MAX_ATTEMPTS) {
                self::clearOtp($user['id']);
                json_error('Too many incorrect attempts. Please request a new OTP.', 429);
            }
            Profile::updateWhere(
                ['reset_otp_attempts' => $tries],
                ' WHERE id = ?',
                [$user['id']],
            );
            $left = self::OTP_MAX_ATTEMPTS - $tries;
            json_error(
                'Incorrect OTP. Please check and try again — '
                . $left . ($left === 1 ? ' attempt' : ' attempts') . ' left.',
                400
            );
        }

        $token = bin2hex(random_bytes(32));
        Profile::updateWhere(
            [
                'reset_otp_hash'      => null,
                'reset_otp_expires'   => null,
                'reset_otp_attempts'  => 0,
                'reset_token_hash'    => password_hash($token, PASSWORD_BCRYPT),
                'reset_token_expires' => date('Y-m-d H:i:s', time() + self::RESET_TOKEN_TTL),
            ],
            ' WHERE id = ?',
            [$user['id']],
        );
        json_out(['ok' => true, 'reset_token' => $token, 'expires_in' => self::RESET_TOKEN_TTL]);
    }

    /**
     * Step 3 of reset: set the new password against the token the OTP check
     * handed back.
     *
     * The OTP itself is not accepted here any more. It was spent at verify
     * time, so there is nothing left to re-check by the time this is called —
     * and a request that arrives without a token is a request that never had
     * a code checked at all. That is what makes the order a rule rather than
     * a habit of the screen.
     */
    private function resetPassword(): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
            json_error('Method not allowed', 405);
        }
        $b = $this->body();
        $user = $this->findResetUser($b);

        $token = trim((string)($b['reset_token'] ?? ''));
        $new   = (string)($b['new_password'] ?? '');
        if ($token === '') {
            json_error('Please verify the OTP before setting a new password', 400);
        }
        if (strlen($new) < 6) {
            json_error('New password must be at least 6 characters', 400);
        }

        $hash    = (string)($user['reset_token_hash'] ?? '');
        $expires = (string)($user['reset_token_expires'] ?? '');
        if ($hash === '' || $expires === '') {
            json_error('Please verify the OTP before setting a new password', 400);
        }
        if (strtotime($expires) < time()) {
            json_error('Your verification has expired. Please request a new OTP.', 400);
        }
        if (!password_verify($token, $hash)) {
            json_error('Your verification is no longer valid. Please request a new OTP.', 400);
        }

        // The token is single-use, and the password it set is the end of the
        // walk: nothing is left behind that could start it again.
        Profile::updateWhere(
            [
                'password_hash'       => password_hash($new, PASSWORD_BCRYPT),
                'reset_otp_hash'      => null,
                'reset_otp_expires'   => null,
                'reset_otp_attempts'  => 0,
                'reset_token_hash'    => null,
                'reset_token_expires' => null,
            ],
            ' WHERE id = ?',
            [$user['id']],
        );
        json_out(['ok' => true]);
    }

    private function me(): void
    {
        $claims = $this->requireAuth();
        $user = Profile::findPublic($claims['sub']);
        if (!$user) {
            json_error('User not found', 404);
        }
        json_out([
            'user'    => ['id' => $user['id'], 'email' => $user['email']],
            'profile' => self::withCustomerDetails($user),
            'license' => License::status(),
        ]);
    }

    /**
     * Fill a customer's profile with the details their customer record holds.
     *
     * `profiles` and `customers` both have address, occupation, aadhaar and
     * pan. For somebody who is a customer, only the second is filled in — by
     * the admin, from documents on file — and the first was a second copy
     * that nothing ever wrote. My Profile read the empty one, so a customer
     * saw four blank boxes beside an admin screen showing all four in full.
     *
     * The customer record wins where it has something. A value sitting on the
     * profile is not thrown away: for an admin or an agent it is the only
     * copy there is, and for a customer it is what fills the gap when the
     * office has not recorded that field yet.
     */
    private static function withCustomerDetails(?array $profile): ?array
    {
        if (!$profile) return null;
        if (($profile['role'] ?? '') !== 'customer') return $profile;
        $customerId = $profile['customer_id'] ?? null;
        if (!$customerId) return $profile;

        // Everything below is an enhancement, and this method runs inside
        // `me` — the first call every page load makes. A profile without the
        // overlay is a profile with four empty fields; a profile that throws
        // is an app that will not start. So the whole of it fails quietly and
        // hands back what it was given.
        try {
            // Named columns, not `*`. This runs inside `me`, the first call
            // every page load makes, and the four scanned KYC images come to
            // about half a megabyte — which was being sent on every navigation
            // for the benefit of no screen at all. Nothing read them.
            $customer = Customer::select(
                ' WHERE id = ?', [$customerId], '', ' LIMIT 1',
                '`id`, `address`, `occupation`, `aadhaar`, `pan`, `photo_url`,'
                . " (`aadhaar_front_url` IS NOT NULL AND `aadhaar_front_url` <> '') AS `has_aadhaar_front`,"
                . " (`aadhaar_back_url`  IS NOT NULL AND `aadhaar_back_url`  <> '') AS `has_aadhaar_back`,"
                . " (`pan_url`           IS NOT NULL AND `pan_url`           <> '') AS `has_pan_doc`,"
                . " (`signature_url`     IS NOT NULL AND `signature_url`     <> '') AS `has_signature`"
            )[0] ?? null;
            if (!$customer) return $profile;

            foreach (['address', 'occupation', 'aadhaar', 'pan'] as $f) {
                $fromCustomer = $customer[$f] ?? null;
                if ($fromCustomer !== null && $fromCustomer !== '') $profile[$f] = $fromCustomer;
            }

            // Which papers the office holds, as four bytes rather than four
            // images. The pictures themselves come from `photo.php`, which
            // already lets a customer fetch her own.
            foreach (['has_aadhaar_front', 'has_aadhaar_back', 'has_pan_doc', 'has_signature'] as $f) {
                $profile[$f] = !empty($customer[$f]);
            }

            /**
             * Her photograph, as her avatar.
             *
             * The admin's customer list draws `customers.photo_url`; her own
             * sidebar draws `profiles.avatar_url`. Nothing kept the second in
             * step until photos started being mirrored on save, so everybody
             * photographed before that has a picture at the office and
             * initials at her own login — which is exactly what was reported.
             *
             * Two things happen here. The profile being returned gets the
             * photo straight away, so her sidebar is right on this very page
             * load; and the blank column is filled in, so every other screen
             * that reads `profiles` catches up too and this stops being a
             * question that can be asked again.
             */
            $photo = (string)($customer['photo_url'] ?? '');
            if ($photo !== '' && (string)($profile['avatar_url'] ?? '') === '') {
                $profile['avatar_url'] = $photo;
                try {
                    Database::pdo()
                        ->prepare("UPDATE `profiles` SET `avatar_url` = ?
                                    WHERE `id` = ? AND (`avatar_url` IS NULL OR `avatar_url` = '')")
                        ->execute([$photo, $profile['id'] ?? '']);
                } catch (\Throwable $e) {
                    // Showing her the photo matters; writing it back is a
                    // tidy-up, and a failed tidy-up must not fail the page.
                    error_log('avatar backfill failed for ' . ($profile['id'] ?? '?') . ': ' . $e->getMessage());
                }
            }
        } catch (\Throwable $e) {
            error_log('withCustomerDetails failed for profile ' . ($profile['id'] ?? '?') . ': ' . $e->getMessage());
        }
        return $profile;
    }}
