<?php
// Company / system settings:
//   - Read (GET): public / any user so branding loads everywhere.
//   - Write (POST/PATCH/PUT): admin / staff with single-row auto-upsert.

class SettingController extends ResourceController
{
    public function handle(): void
    {
        $method = $_SERVER['REQUEST_METHOD'] ?? 'GET';

        if ($method === 'GET') {
            ensure_sequential_codes();
            self::syncCompanyName();
            $this->index();
            return;
        }

        // Writes require auth
        $claims = $this->requireAuth();
        $role = strtolower(trim($claims['role'] ?? ''));
        if (!$role && !empty($claims['sub'])) {
            $p = Profile::firstRaw(' WHERE id = ?', [$claims['sub']]);
            if ($p) $role = strtolower(trim($p['role'] ?? ''));
        }
        if ($role !== 'admin' && $role !== 'agent') {
            json_error('Only admins or staff can change settings', 403);
        }

        // The company's name is set by the Super Admin (Companies & Plans) and
        // lives in finvexa_master. A company cannot rename itself from here:
        // whatever it sends, the name stays the one the Super Admin gave it.
        // CloudHawk's own company is the exception — its admins are the Super
        // Admin's people — and a rename there is copied to the master record.
        $body = $this->body();
        if (array_key_exists('company_name', $body)) {
            if (Tenant::isDefault()) {
                $name = trim((string)$body['company_name']);
                if ($name !== '') {
                    Tenant::master()->prepare('UPDATE tenants SET company_name = ?, updated_at = ? WHERE id = ?')
                        ->execute([$name, date('Y-m-d H:i:s'), Tenant::DEFAULT_ID]);
                }
            } else {
                $body['company_name'] = Tenant::current()['company_name'];
                $GLOBALS['__json_body_override'] = $body;
            }
        }
        // The logo is the platform's, changed only by the Super Admin in
        // CloudHawk's own settings. A registered company's request to change
        // it is dropped; the rest of the save goes through.
        if (array_key_exists('logo_url', $body) && !Tenant::isDefault()) {
            unset($body['logo_url']);
            $GLOBALS['__json_body_override'] = $body;
        }

        // Ensure single-row settings table exists
        $existing = Database::pdo()->query("SELECT id FROM settings LIMIT 1")->fetch(PDO::FETCH_ASSOC);

        if ($method === 'POST') {
            if ($existing) {
                $_GET['id'] = 'eq.' . $existing['id'];
                $this->update();
            } else {
                $this->store();
            }
            return;
        }

        if ($method === 'PATCH' || $method === 'PUT') {
            if (!$existing) {
                $this->store();
            } else {
                if (empty($_GET['id'])) {
                    $_GET['id'] = 'eq.' . $existing['id'];
                }
                $this->update();
            }
            return;
        }

        if ($method === 'DELETE') {
            $this->destroy();
            return;
        }

        json_error('Method not allowed', 405);
    }

    /**
     * Keep the settings row's company name equal to the Super Admin's.
     * Tenant::updateDetails copies a rename across when it happens; this
     * repairs a row that drifted anyway (an older build, a manual edit).
     */
    private static function syncCompanyName(): void
    {
        if (Tenant::isDefault()) return;
        $name = Tenant::current()['company_name'] ?? '';
        if ($name === '') return;
        try {
            Database::pdo()->prepare('UPDATE settings SET company_name = ? WHERE company_name <> ?')->execute([$name, $name]);
        } catch (\Throwable $e) {
            error_log('Company name sync failed: ' . $e->getMessage());
        }
    }
}
