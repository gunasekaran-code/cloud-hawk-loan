<?php
// Copy this file to config.local.php (same folder) and fill in real values.
// config.local.php is git-ignored, so the secrets never reach GitHub.
return [
    'db_pass_local' => '',   // XAMPP MySQL password
    'db_pass_live'  => '',   // live server (cPanel) MySQL password
    'jwt_secret'    => '',   // long random string
    'smtp_pass'     => '',   // 16-char Gmail App Password
];
