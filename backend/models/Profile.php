<?php
class Profile extends Model
{
    protected static string $table = 'profiles';
    protected static array $hidden = [
        'password_hash', 'reset_otp_hash', 'reset_otp_expires',
        'reset_otp_attempts', 'reset_token_hash', 'reset_token_expires',
    ];

    /**
     * The avatar is a base64 data URL, and it does not belong in a list.
     *
     * Agent Management asks for every profile and draws a 36px face next to
     * each name. With eight agents and sixty customer logins on file that one
     * request answered with 1.88 MB, of which 1.85 MB was photographs — and
     * the table could not paint a single name until the last one had landed.
     * The screen needs four columns out of that to decide anything.
     *
     * Hidden from the default list, `has_photo` reports whether there is one,
     * and `photo.php` serves it per row: lazily, cached, and 304 thereafter.
     * Naming the column explicitly still works, which is how sign-in and
     * `me` get the signed-in user's own picture in a single row.
     */
    protected static array $heavy = ['avatar_url'];

    /** @var array<string,string> */
    protected static array $presence = ['avatar_url' => 'has_photo'];

    public static function findByEmail(string $email): ?array
    {
        return static::firstRaw(' WHERE email = ?', [$email]);
    }

    public static function findByIdentifier(string $input): ?array
    {
        $input = trim($input);
        if ($input === '') return null;
        if (str_contains($input, '@')) {
            return static::firstRaw(' WHERE LOWER(email) = LOWER(?)', [$input]);
        }
        $digits = preg_replace('/\D+/', '', $input);
        if ($digits !== '') {
            return static::firstRaw(
                ' WHERE LOWER(email) = LOWER(?) OR mobile = ? OR REPLACE(REPLACE(REPLACE(mobile, " ", ""), "-", ""), "+", "") LIKE ?',
                [strtolower($input), $input, '%' . $digits]
            );
        }
        return static::firstRaw(' WHERE LOWER(email) = LOWER(?) OR mobile = ?', [strtolower($input), $input]);
    }

    /**
     * Who holds this email: `free`, `active`, or `deleted`.
     *
     * `profiles.email` is UNIQUE over every row in the table. The index has no
     * idea what `delflag` means, so a soft-deleted login still holds its
     * address — and this used to ask `WHERE email = ? AND delflag = 0`, which
     * reported an email as free that the database would then refuse. The check
     * said yes, the INSERT said no, and `SQLSTATE[23000] … Duplicate entry
     * 'testdemo@gmail.com' for key 'email'` went to the screen.
     *
     * Deleted rows are counted, because the index counts them. They are
     * reported apart from live ones because the two are different problems for
     * whoever is filling in the form: one address belongs to somebody, the
     * other belongs to a record in the Recycle Bin, and only the second has a
     * way out that is not "use a different email".
     *
     * This is not the same question as `mobileTaken`, which ignores deleted
     * logins quite deliberately — there is no unique index on `mobile`, so a
     * deleted login there really does hold nothing.
     */
    public static function emailStatus(string $email, ?string $exceptId = null): string
    {
        $email = trim($email);
        if ($email === '') return 'free';

        $sql = 'SELECT delflag FROM profiles WHERE LOWER(email) = LOWER(?)';
        $binds = [$email];
        if ($exceptId) {
            $sql .= ' AND id <> ?';
            $binds[] = $exceptId;
        }
        // A live holder is the more useful answer when, somehow, there are both.
        $sql .= ' ORDER BY delflag ASC LIMIT 1';
        $stmt = Database::pdo()->prepare($sql);
        $stmt->execute($binds);
        $row = $stmt->fetch();
        if ($row === false) return 'free';
        return (int)($row['delflag'] ?? 0) === 1 ? 'deleted' : 'active';
    }

    /** Whether anything at all holds this email — deleted logins included. */
    public static function emailTaken(string $email, ?string $exceptId = null): bool
    {
        return static::emailStatus($email, $exceptId) !== 'free';
    }

    /**
     * What to tell someone whose email will not go in.
     *
     * A live holder leaves one option. A deleted one leaves two, and saying so
     * is the difference between a form that is stuck and a form that is not.
     */
    public static function emailTakenMessage(string $status): string
    {
        return $status === 'deleted'
            ? 'That email belongs to a deleted login. Restore it from the Recycle Bin, or use a different email address.'
            : 'That email is already registered';
    }

    /**
     * Is this mobile number already used by another login?
     *
     * Matters because sign-in accepts a mobile number as the identifier: two
     * active profiles sharing one number would make login pick one at random.
     * Digits are compared so "+91 98765 43210" and "9876543210" collide.
     * Soft-deleted profiles are ignored — a deleted login holds nothing.
     */
    public static function mobileTaken(string $mobile, ?string $exceptId = null): bool
    {
        $digits = preg_replace('/\D+/', '', $mobile);
        if ($digits === '') return false;

        $sql = "SELECT COUNT(*) FROM profiles
                WHERE delflag = 0
                  AND REPLACE(REPLACE(REPLACE(IFNULL(mobile, ''), ' ', ''), '-', ''), '+', '') LIKE ?";
        $binds = ['%' . $digits];
        if ($exceptId) {
            $sql .= ' AND id <> ?';
            $binds[] = $exceptId;
        }
        $stmt = Database::pdo()->prepare($sql);
        $stmt->execute($binds);
        return (int)$stmt->fetchColumn() > 0;
    }

    public static function findPublic(string $id): ?array
    {
        $rows = static::select(' WHERE id = ?', [$id], '', ' LIMIT 1');
        return $rows[0] ?? null;
    }

    /** The login profile linked to a customers row, if any. */
    public static function findByCustomerId(string $customerId): ?array
    {
        return static::firstRaw(' WHERE customer_id = ? AND role = ?', [$customerId, 'customer']);
    }
}
