<?php
// Entry point → GatewayController.  A company's own online payments from its customers.
require_once __DIR__ . '/bootstrap.php';
send_cors();

(new GatewayController())->handle();
