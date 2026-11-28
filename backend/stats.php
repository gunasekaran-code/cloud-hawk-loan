<?php
// Entry point → StatsController. The figures the public pages show.
//   GET /backend/stats.php → { customers, loans, receipts }
//
// No token: the sign-in and landing pages ask before anyone has one. Counts
// only — see the controller for what is deliberately not here.
require_once __DIR__ . '/bootstrap.php';
send_cors();

(new StatsController())->handle();
