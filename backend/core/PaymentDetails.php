<?php
// ============================================================
//  "Where to pay" details — UPI ID, an optional uploaded QR image, and a bank
//  account. One shape, two owners:
//    - CloudHawk's, for companies paying for a plan   (Billing, master DB)
//    - each company's own, for its customers' EMIs    (Gateway, company DB)
// ============================================================

class PaymentDetails
{
    public const KEYS = [
        'upi_id', 'payee_name', 'qr_image',
        'bank_account_name', 'bank_account_number', 'bank_ifsc', 'bank_name', 'bank_branch', 'bank_account_type',
        'instructions',
    ];
    private const MAX_QR_BYTES = 1_500_000;

    /** The submitted keys, trimmed and checked. Exits with a 400 on bad input. */
    public static function clean(array $b): array
    {
        $v = [];
        foreach (self::KEYS as $k) {
            if (array_key_exists($k, $b)) $v[$k] = trim((string)$b[$k]);
        }

        if (!empty($v['upi_id']) && !preg_match('/^[A-Za-z0-9._-]{2,256}@[A-Za-z][A-Za-z0-9.]{1,64}$/', $v['upi_id'])) {
            json_error('Enter a valid UPI ID, e.g. yourname@okhdfcbank', 400);
        }
        if (!empty($v['qr_image'])) {
            if (!preg_match('#^data:image/(png|jpe?g|webp);base64,#', $v['qr_image'])) json_error('The QR code must be an image', 400);
            if (strlen($v['qr_image']) > self::MAX_QR_BYTES) json_error('The QR image is too large', 400);
        }
        if (isset($v['bank_ifsc'])) {
            $v['bank_ifsc'] = strtoupper($v['bank_ifsc']);
            if ($v['bank_ifsc'] !== '' && !preg_match('/^[A-Z]{4}0[A-Z0-9]{6}$/', $v['bank_ifsc'])) {
                json_error('Enter a valid 11-character IFSC code, e.g. HDFC0001234', 400);
            }
        }
        if (isset($v['bank_account_number'])) {
            $v['bank_account_number'] = preg_replace('/\s+/', '', $v['bank_account_number']);
            if ($v['bank_account_number'] !== '' && !preg_match('/^\d{9,18}$/', $v['bank_account_number'])) {
                json_error('Account number should be 9 to 18 digits', 400);
            }
        }
        $bank = array_filter([$v['bank_account_name'] ?? '', $v['bank_account_number'] ?? '', $v['bank_ifsc'] ?? '']);
        if ($bank && count($bank) < 3) {
            json_error('For bank transfer, fill account name, account number and IFSC together', 400);
        }
        return $v;
    }

    /** True when at least one way to pay is filled in. */
    public static function usable(array $s): bool
    {
        return !empty($s['upi_id']) || !empty($s['qr_image'])
            || (!empty($s['bank_account_name']) && !empty($s['bank_account_number']) && !empty($s['bank_ifsc']));
    }
}
