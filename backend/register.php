<?php
// Entry point → RegistrationController.  Public company sign-up with email verification.
require_once __DIR__ . '/bootstrap.php';
send_cors();

(new RegistrationController())->handle();
