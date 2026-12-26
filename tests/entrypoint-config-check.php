<?php
// Loaded from the transformed served tree by tests/entrypoint-cli.sh. Avoid a
// database: wp-config.php's normal wp-settings.php require is replaced with an
// empty file, while all Docker environment and config-extra handling still runs.
$eeStub = sys_get_temp_dir() . '/ee-wp-config-check-' . getmypid();
if (!mkdir($eeStub, 0700) && !is_dir($eeStub)) {
	throw new RuntimeException('cannot create config test stub');
}
file_put_contents($eeStub . '/wp-settings.php', '');
define('ABSPATH', $eeStub . '/');
require __DIR__ . '/wp-config.php';
echo json_encode(array(
	'mode' => defined('EE_CONFIG_CHECK') ? EE_CONFIG_CHECK : null,
	'conditional' => defined('EE_CONFIG_CHECK_IF') ? EE_CONFIG_CHECK_IF : null,
), JSON_THROW_ON_ERROR), "\n";
unlink($eeStub . '/wp-settings.php');
rmdir($eeStub);
