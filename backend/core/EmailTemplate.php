<?php
// ============================================================
//  The look of every Finvexa email.
//
//  Email clients are not browsers: Gmail strips <style> blocks in places,
//  ignores SVG and most of CSS layout, and Outlook renders with Word. So this
//  is tables and inline styles only, with web-safe font stacks, and every
//  colour is solid (gradients are a bonus where supported, never relied on).
//
//  Navy #0d1226 and gold #b8862b are the app's own colours.
// ============================================================

class EmailTemplate
{
    private const NAVY  = '#0d1226';
    private const GOLD  = '#b8862b';
    private const GOLD_LIGHT = '#f6e7c1';
    private const INK   = '#1d2440';
    private const MUTED = '#6b7393';
    private const FONT  = "'Segoe UI',Roboto,Helvetica,Arial,sans-serif";

    public static function e($v): string
    {
        return htmlspecialchars((string)$v, ENT_QUOTES, 'UTF-8');
    }

    /**
     * A whole email.
     *   eyebrow    small label in the header pill, e.g. "EMAIL VERIFICATION"
     *   preheader  hidden text shown next to the subject in the inbox list
     *   title      big heading
     *   intro      HTML paragraph under the heading
     *   body       HTML blocks (codeBlock, rows, steps, notice…)
     *   footnote   HTML, small print above the footer
     *   to         recipient address, named in the footer
     */
    public static function layout(array $o): string
    {
        $e = [self::class, 'e'];
        $eyebrow   = $e($o['eyebrow'] ?? 'FINVEXA');
        $preheader = $e($o['preheader'] ?? '');
        $title     = $e($o['title'] ?? '');
        $intro     = $o['intro'] ?? '';
        $body      = $o['body'] ?? '';
        $footnote  = $o['footnote'] ?? '';
        $to        = !empty($o['to']) ? 'Sent to ' . $e($o['to']) . ' &middot; ' : '';
        $year      = date('Y');
        $navy = self::NAVY; $gold = self::GOLD; $ink = self::INK; $muted = self::MUTED; $font = self::FONT;

        return <<<HTML
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light"><meta name="supported-color-schemes" content="light">
<title>$title</title>
</head>
<body style="margin:0;padding:0;background:#efe9dc;-webkit-text-size-adjust:100%;">
<div style="display:none;max-height:0;overflow:hidden;opacity:0;color:#efe9dc;font-size:1px;line-height:1px;">$preheader&#8203;&nbsp;&#8203;&nbsp;&#8203;&nbsp;&#8203;&nbsp;&#8203;&nbsp;&#8203;&nbsp;</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#efe9dc;">
<tr><td align="center" style="padding:36px 14px;">

  <table role="presentation" width="560" cellpadding="0" cellspacing="0" style="width:560px;max-width:100%;">

    <!-- gold rule -->
    <tr><td style="height:6px;background:$gold;background-image:linear-gradient(90deg,#8a5f13,#e2b65a,#8a5f13);border-radius:22px 22px 0 0;font-size:0;line-height:0;">&nbsp;</td></tr>

    <!-- header -->
    <tr><td style="background:$navy;padding:26px 32px 24px;">
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>
        <td valign="middle">
          <table role="presentation" cellpadding="0" cellspacing="0"><tr>
            <td valign="middle" style="width:46px;height:46px;border-radius:14px;background:$gold;background-image:linear-gradient(135deg,#f0cf7a,#a87615);text-align:center;font-family:Georgia,'Times New Roman',serif;font-size:20px;font-weight:bold;color:$navy;line-height:46px;">F</td>
            <td valign="middle" style="padding-left:14px;font-family:$font;">
              <div style="font-size:22px;font-weight:800;color:#ffffff;letter-spacing:-0.4px;line-height:1.1;">NambikkaiFin</div>
              <div style="font-size:10px;font-weight:700;color:#e2b65a;letter-spacing:3px;line-height:1.6;">BY CLOUDHAWK</div>
            </td>
          </tr></table>
        </td>
        <td valign="middle" align="right">
          <span style="display:inline-block;font-family:$font;font-size:10px;font-weight:700;letter-spacing:1.6px;color:#e2b65a;border:1px solid #4a3a1a;border-radius:999px;padding:6px 12px;">$eyebrow</span>
        </td>
      </tr></table>
    </td></tr>

    <!-- body -->
    <tr><td style="background:#ffffff;padding:36px 36px 8px;font-family:$font;">
      <h1 style="margin:0 0 10px;font-size:24px;line-height:1.25;font-weight:800;color:$ink;letter-spacing:-0.3px;">$title</h1>
      <div style="margin:0 0 26px;font-size:15px;line-height:1.6;color:$muted;">$intro</div>
      $body
    </td></tr>

    <!-- small print -->
    <tr><td style="background:#ffffff;padding:6px 36px 30px;font-family:$font;font-size:12.5px;line-height:1.6;color:$muted;">$footnote</td></tr>

    <!-- footer -->
    <tr><td style="background:#f8f5ee;border-top:1px solid #ece4d2;border-radius:0 0 22px 22px;padding:22px 36px;font-family:$font;">
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>
        <td style="font-size:12px;line-height:1.6;color:#8a8fa8;">
          <strong style="color:$ink;">NambikkaiFin</strong> &middot; Loans, collections, chits &amp; funds &mdash; in one place.<br>
          {$to}&copy; $year CloudHawk &middot; <a href="https://www.cloudhawk.in" style="color:$gold;text-decoration:none;font-weight:600;">cloudhawk.in</a>
        </td>
      </tr></table>
    </td></tr>

  </table>

</td></tr>
</table>
</body>
</html>
HTML;
    }

    /** The code, one digit per tile, with its expiry underneath. */
    public static function codeBlock(string $code, string $expiry): string
    {
        $cells = '';
        foreach (str_split($code) as $i => $d) {
            $gap = $i === 0 ? '' : 'padding-left:8px;';
            $cells .= '<td style="' . $gap . '"><div style="width:50px;height:62px;line-height:62px;text-align:center;'
                . 'background:#fffaf0;border:2px solid #e9cf8f;border-radius:12px;'
                . "font-family:'Courier New',Courier,monospace;font-size:30px;font-weight:bold;color:#7a5410;\">"
                . self::e($d) . '</div></td>';
        }
        return '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 6px;">'
            . '<tr><td align="center" style="background:' . self::NAVY . ';border-radius:18px;padding:26px 12px 20px;">'
            . '<div style="font-family:' . self::FONT . ';font-size:11px;font-weight:700;letter-spacing:2.4px;color:#e2b65a;margin-bottom:16px;">YOUR VERIFICATION CODE</div>'
            . '<table role="presentation" cellpadding="0" cellspacing="0"><tr>' . $cells . '</tr></table>'
            . '<div style="font-family:' . self::FONT . ';font-size:12.5px;color:#aab1cf;margin-top:16px;">&#9201; ' . $expiry . '</div>'
            . '</td></tr></table>';
    }

    /** Label / value pairs. */
    public static function rows(array $rows): string
    {
        $out = '';
        $last = count($rows) - 1;
        $i = 0;
        foreach ($rows as $k => $v) {
            $border = $i++ < $last ? 'border-bottom:1px solid #f0ebe0;' : '';
            $out .= '<tr><td style="' . $border . 'padding:11px 0;font-size:13px;color:' . self::MUTED . ';width:130px;">' . self::e($k) . '</td>'
                  . '<td style="' . $border . 'padding:11px 0;font-size:14px;color:' . self::INK . ';font-weight:700;">' . self::e($v) . '</td></tr>';
        }
        return '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#fbf8f1;border:1px solid #efe6d2;'
            . 'border-radius:14px;margin:0 0 22px;"><tr><td style="padding:6px 20px;">'
            . '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="font-family:' . self::FONT . ';">' . $out . '</table>'
            . '</td></tr></table>';
    }

    /** "What happens next" — numbered steps, each [title, text]. */
    public static function steps(string $heading, array $steps): string
    {
        $out = '';
        foreach (array_values($steps) as $i => [$t, $d]) {
            $out .= '<tr><td valign="top" style="width:40px;padding:0 0 16px;">'
                . '<div style="width:28px;height:28px;line-height:28px;border-radius:50%;background:' . self::GOLD_LIGHT . ';'
                . 'color:#7a5410;font-weight:800;font-size:13px;text-align:center;">' . ($i + 1) . '</div></td>'
                . '<td valign="top" style="padding:3px 0 16px;font-size:14px;line-height:1.5;color:' . self::INK . ';">'
                . '<strong>' . self::e($t) . '</strong><br><span style="color:' . self::MUTED . ';font-size:13.5px;">' . self::e($d) . '</span></td></tr>';
        }
        return '<div style="font-family:' . self::FONT . ';font-size:11px;font-weight:700;letter-spacing:2px;color:' . self::GOLD . ';margin:26px 0 14px;">'
            . self::e(strtoupper($heading)) . '</div>'
            . '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="font-family:' . self::FONT . ';">' . $out . '</table>';
    }

    /** A highlighted note. $tone: info | warn | success | danger. */
    public static function notice(string $html, string $tone = 'info'): string
    {
        [$bg, $bar, $fg] = match ($tone) {
            'warn'    => ['#fff8e8', '#e2b65a', '#6b4e12'],
            'success' => ['#ecfaf3', '#2fa36b', '#17583a'],
            'danger'  => ['#fdeff0', '#d9475a', '#7a1f2b'],
            default   => ['#f1f4fb', '#5b6fb5', '#2c3766'],
        };
        return '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 22px;"><tr>'
            . '<td style="width:4px;background:' . $bar . ';border-radius:4px 0 0 4px;font-size:0;">&nbsp;</td>'
            . '<td style="background:' . $bg . ';border-radius:0 12px 12px 0;padding:14px 18px;font-family:' . self::FONT . ';'
            . 'font-size:13.5px;line-height:1.55;color:' . $fg . ';">' . $html . '</td></tr></table>';
    }

    /** A call-to-action button (bulletproof: a padded table cell, not a styled <a> alone). */
    public static function button(string $label, string $href): string
    {
        return '<table role="presentation" cellpadding="0" cellspacing="0" style="margin:4px 0 24px;"><tr>'
            . '<td style="background:' . self::GOLD . ';border-radius:12px;">'
            . '<a href="' . self::e($href) . '" style="display:inline-block;padding:13px 26px;font-family:' . self::FONT . ';'
            . 'font-size:14px;font-weight:700;color:#ffffff;text-decoration:none;">' . self::e($label) . ' &rarr;</a>'
            . '</td></tr></table>';
    }
}
