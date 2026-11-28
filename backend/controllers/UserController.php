<?php
// Admin-only user management: create/update login accounts with bcrypt hashing.

class UserController extends Controller
{
    private const ROLES = ['admin', 'agent', 'customer'];

    public function handle(): void
    {
        $claims = $this->requireAuth();
        $role   = strtolower(trim($claims['role'] ?? ''));
        if (!$role && !empty($claims['sub'])) {
            $p = Profile::firstRaw(' WHERE id = ?', [$claims['sub']]);
            if ($p) $role = strtolower(trim($p['role'] ?? ''));
        }
        if ($role !== 'admin' && $role !== 'agent') {
            json_error('Only admins or agents can manage user accounts', 403);
        }
        // Nobody but a Super Admin may edit or delete the Super Admin account.
        $targetId = $_GET['id'] ?? '';
        if ($targetId !== '' && empty($claims['is_superadmin'])) {
            $target = Profile::firstRaw(' WHERE id = ?', [$targetId]);
            if ($target && License::isSuperadmin($target)) {
                json_error('User not found', 404);
            }
        }
        switch ($_SERVER['REQUEST_METHOD'] ?? '') {
            case 'POST':   $this->store();   break;
            case 'PATCH':
            case 'PUT':    $this->update();  break;
            case 'DELETE': $this->destroy(); break;
            default:       json_error('Method not allowed', 405);
        }
    }

    /**
     * Extra contact numbers as digits separated by commas.
     *
     * Same rule as the customer endpoint: non-digits dropped, blanks and
     * duplicates removed, the primary number not repeated, four at most. The
     * column is never the one sign-in resolves, so nothing here can change who
     * can log in.
     */
    private static function phoneList($v, ?string $primary = null): ?string
    {
        if ($v === null) return null;
        $parts = is_array($v) ? $v : explode(',', (string)$v);
        $primaryDigits = preg_replace('/\D+/', '', (string)$primary);
        $out = [];
        foreach ($parts as $p) {
            $d = preg_replace('/\D+/', '', (string)$p);
            if ($d === '' || strlen($d) > 15) continue;
            if ($primaryDigits !== '' && $d === $primaryDigits) continue;
            if (in_array($d, $out, true)) continue;
            $out[] = $d;
            if (count($out) >= 4) break;
        }
        return $out ? implode(',', $out) : null;
    }

    private static function clean($v): ?string    {
        $v = is_string($v) ? trim($v) : '';
        return $v === '' ? null : $v;
    }

    private function role($role): string
    {
        $role = $role ?: 'agent';
        if (!in_array($role, self::ROLES, true)) {
            json_error('Invalid role', 400);
        }
        return $role;
    }

    public static function genUserCode(string $role): string
    {
        $pdo = Database::pdo();
        $prefix = ($role === 'admin') ? 'FVX-ADM-' : (($role === 'agent') ? 'FVX-STF-' : 'FVX-CUS-');
        $stmt = $pdo->query("SELECT user_code FROM profiles WHERE user_code LIKE '{$prefix}%'");
        $maxNum = 0;
        while ($row = $stmt->fetch(PDO::FETCH_ASSOC)) {
            if (preg_match('/' . preg_quote($prefix, '/') . '(\d+)/i', $row['user_code'], $m)) {
                $num = (int)$m[1];
                if ($num > $maxNum) $maxNum = $num;
            }
        }
        if ($maxNum === 0) {
            $maxNum = (int)$pdo->query("SELECT COUNT(*) FROM profiles WHERE role = " . $pdo->quote($role))->fetchColumn();
        }
        return sprintf('%s%04d', $prefix, $maxNum + 1);
    }

    private function store(): void
    {
        $b = $this->body();
        $full_name = self::clean($b['full_name'] ?? null);
        $email = strtolower((string)(self::clean($b['email'] ?? null) ?? ''));
        $password = (string)($b['password'] ?? '');

        if (!$full_name) json_error('Full name is required', 400);
        if (!$email || !filter_var($email, FILTER_VALIDATE_EMAIL)) json_error('A valid email is required', 400);
        if (strlen($password) < 6) json_error('Password must be at least 6 characters', 400);
        $held = Profile::emailStatus($email);
        if ($held !== 'free') json_error(Profile::emailTakenMessage($held), 409);

        $userRole = $this->role($b['role'] ?? null);
        $userCode = self::clean($b['user_code'] ?? null) ?? self::genUserCode($userRole);

        $rows = Profile::insertRows([[
            'email'         => $email,
            'password_hash' => password_hash($password, PASSWORD_BCRYPT),
            'full_name'     => $full_name,
            'mobile'        => self::clean($b['mobile'] ?? null),
            'alt_mobiles'   => self::phoneList($b['alt_mobiles'] ?? null, $b['mobile'] ?? null),
            'role'          => $userRole,
            'user_code'     => $userCode,
            'customer_id'   => self::clean($b['customer_id'] ?? null),
            'address'       => self::clean($b['address'] ?? null),
            'aadhaar'       => self::clean($b['aadhaar'] ?? null),
            'pan'           => self::clean($b['pan'] ?? null),
            'occupation'    => self::clean($b['occupation'] ?? null),
            'status'        => ($b['status'] ?? 'active') === 'inactive' ? 'inactive' : 'active',
            'avatar_url'    => self::clean($b['avatar_url'] ?? null),
        ]]);
        json_out($rows[0] ?? null, 201);
    }

    private function update(): void
    {
        $id = $_GET['id'] ?? '';
        if ($id === '') json_error('Missing user id', 400);
        // Kept, not discarded: an edit that changes only the extra numbers
        // still has to know the primary one to avoid repeating it.
        $existing = Profile::findPublic($id);
        if (!$existing) json_error('User not found', 404);
        $b = $this->body();

        $data = [];
        if (array_key_exists('full_name', $b)) {
            $fn = self::clean($b['full_name']);
            if (!$fn) json_error('Full name cannot be empty', 400);
            $data['full_name'] = $fn;
        }
        foreach (['mobile', 'avatar_url', 'address', 'aadhaar', 'pan', 'occupation'] as $f) {
            if (array_key_exists($f, $b)) $data[$f] = self::clean($b[$f]);
        }
        if (array_key_exists('alt_mobiles', $b)) {
            // Against the number being saved when there is one, else the
            // one already on the row, so an edit that touches only the
            // extras still cannot duplicate the primary.
            $primary = array_key_exists('mobile', $b) ? $b['mobile'] : ($existing['mobile'] ?? null);
            $data['alt_mobiles'] = self::phoneList($b['alt_mobiles'], $primary);
        }
        if (array_key_exists('status', $b)) $data['status'] = $b['status'] === 'inactive' ? 'inactive' : 'active';
        if (array_key_exists('role', $b))   $data['role'] = $this->role($b['role']);

        if (array_key_exists('email', $b)) {
            $email = strtolower((string)(self::clean($b['email']) ?? ''));
            if (!$email || !filter_var($email, FILTER_VALIDATE_EMAIL)) json_error('A valid email is required', 400);
            $held = Profile::emailStatus($email, $id);
            if ($held !== 'free') json_error(Profile::emailTakenMessage($held), 409);
            $data['email'] = $email;
        }
        if (!empty($b['password'])) {
            if (strlen((string)$b['password']) < 6) json_error('Password must be at least 6 characters', 400);
            $data['password_hash'] = password_hash((string)$b['password'], PASSWORD_BCRYPT);
        }
        if (!$data) json_error('Nothing to update', 400);

        $rows = Profile::updateWhere($data, ' WHERE id = ?', [$id]);
        json_out($rows[0] ?? null);
    }

    private function destroy(): void
    {
        $id = $_GET['id'] ?? '';
        if ($id === '') json_error('Missing user id', 400);
        try {
            // This endpoint deletes profiles directly instead of going through
            // ResourceController, so it has to archive for itself — otherwise a
            // user removed from User Management would skip the recycle bin.
            $claims = $this->requireAuth();
            RecycleBinService::capture('profiles', [['id' => $id]], $claims);

            // Soft delete, matching every other table. The email is released
            // first: it is UNIQUE, so a flagged row would keep it claimed and
            // the replacement account could never be created with it.
            $existing = Profile::firstRaw(' WHERE id = ?', [$id]);
            if ($existing) {
                release_unique_columns('profiles', [$existing]);
            }
            Profile::updateWhere(
                [
                    'delflag'    => 1,
                    'deleted_at' => date('Y-m-d H:i:s'),
                    'deleted_by' => $claims['sub'] ?? null,
                ],
                ' WHERE id = ?',
                [$id]
            );
            json_out(['success' => true]);
        } catch (\Throwable $e) {
            json_error('Delete failed: ' . safe_db_message($e), 400);
        }
    }
}
