<?php
// Entry point → LicenseController.  Trial / license status and Super Admin controls.
require_once __DIR__ . '/bootstrap.php';
send_cors();

(new LicenseController())->handle();
