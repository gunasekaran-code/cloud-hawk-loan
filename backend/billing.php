<?php
// Entry point → BillingController.  Plans, plan payments and their approval.
require_once __DIR__ . '/bootstrap.php';
send_cors();

(new BillingController())->handle();
