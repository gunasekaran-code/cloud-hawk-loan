<?php
// ============================================================
//  Subscription plans (finvexa_master.plans), managed by the Super Admin.
//  Assigning one to a company activates it for `duration_days`
//  (0 = no end date). See LicenseController ?action=assign_plan.
// ============================================================

class Plan
{
    public static function all(): array
    {
        $rows = Tenant::master()->query(
            'SELECT p.*, (SELECT COUNT(*) FROM tenants t WHERE t.plan_id = p.id) AS companies
               FROM plans p ORDER BY p.is_active DESC, p.duration_days, p.price'
        )->fetchAll();
        foreach ($rows as &$r) {
            $r['id'] = (int)$r['id'];
            $r['price'] = (float)$r['price'];
            $r['duration_days'] = (int)$r['duration_days'];
            $r['is_active'] = (bool)$r['is_active'];
            $r['companies'] = (int)$r['companies'];
        }
        return $rows;
    }

    public static function find(int $id): ?array
    {
        $st = Tenant::master()->prepare('SELECT * FROM plans WHERE id = ?');
        $st->execute([$id]);
        return $st->fetch() ?: null;
    }

    /** Create (no id) or update (with id). Returns the saved plan id. */
    public static function save(array $b): int
    {
        $name = trim((string)($b['name'] ?? ''));
        if ($name === '' || mb_strlen($name) > 100) json_error('Plan name is required (max 100 characters)', 400);
        $price = (float)($b['price'] ?? 0);
        if ($price < 0) json_error('Price cannot be negative', 400);
        $days = (int)($b['duration_days'] ?? 0);
        if ($days < 0 || $days > 3650) json_error('Duration must be between 0 and 3650 days', 400);
        $desc = trim((string)($b['description'] ?? ''));
        $active = !array_key_exists('is_active', $b) || !empty($b['is_active']) ? 1 : 0;
        $now = date('Y-m-d H:i:s');

        $id = (int)($b['id'] ?? 0);
        if ($id > 0) {
            if (!self::find($id)) json_error('Plan not found', 404);
            Tenant::master()->prepare(
                'UPDATE plans SET name = ?, price = ?, duration_days = ?, description = ?, is_active = ?, updated_at = ? WHERE id = ?'
            )->execute([$name, $price, $days, $desc ?: null, $active, $now, $id]);
            return $id;
        }
        Tenant::master()->prepare(
            'INSERT INTO plans (name, price, duration_days, description, is_active, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)'
        )->execute([$name, $price, $days, $desc ?: null, $active, $now, $now]);
        return (int)Tenant::master()->lastInsertId();
    }

    /** Companies on this plan keep their current end date; they just no longer name a plan. */
    public static function delete(int $id): void
    {
        if (!self::find($id)) json_error('Plan not found', 404);
        $m = Tenant::master();
        $m->prepare('UPDATE tenants SET plan_id = NULL WHERE plan_id = ?')->execute([$id]);
        $m->prepare('DELETE FROM plans WHERE id = ?')->execute([$id]);
    }
}
