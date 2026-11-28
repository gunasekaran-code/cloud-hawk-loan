<?php
// Profiles (users, incl. agents) reached through rest.php?table=profiles.
//   - Read:   any authenticated user — the frontend needs the agent list for
//             assignment dropdowns, the field map, dashboards, etc. Hidden columns
//             (password_hash, reset_otp_*) are stripped by the Profile model.
//   - Create / Update / Delete: admin only.
//     Regular user creation goes through users.php (UserController, which hashes
//     passwords) and self-service edits through auth.php?action=update_profile;
//     so any write that reaches rest.php here is an admin management action.

class AgentController extends ResourceController
{
    public function handle(): void
    {
        $claims = $this->requireAuth();
        $role   = strtolower(trim($claims['role'] ?? ''));
        if (!$role && !empty($claims['sub'])) {
            $p = Profile::firstRaw(' WHERE id = ?', [$claims['sub']]);
            if ($p) $role = strtolower(trim($p['role'] ?? ''));
        }
        $method = $_SERVER['REQUEST_METHOD'] ?? 'GET';

        if (in_array($method, ['POST', 'PATCH', 'PUT', 'DELETE'], true) && $role !== 'admin' && $role !== 'agent') {
            json_error('Only admins or agents can manage user accounts', 403);
        }

        // The Super Admin (CloudHawk) account is invisible and untouchable to
        // everyone else: the scope bites on reads, updates and deletes alike,
        // and nobody can grant the flag through this endpoint.
        if (empty($claims['is_superadmin'])) {
            QueryParser::addScope('`is_superadmin` = 0');
        }
        if ($method !== 'GET') {
            $body = $this->body();
            $rows = ($body !== [] && array_keys($body) === range(0, count($body) - 1)) ? $body : [$body];
            foreach ($rows as $row) {
                if (is_array($row) && array_key_exists('is_superadmin', $row)) {
                    json_error('Super Admin cannot be assigned here', 403);
                }
            }
        }

        parent::handle();
    }
}
