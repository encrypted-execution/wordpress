#!/usr/bin/env bash
set -Eeuo pipefail

# WordPress mount point (user mounts here)
WORDPRESS_SOURCE="/wordpress"
# WordPress working directory (Apache serves from here)
WORDPRESS_TARGET="/var/www/html"
# Dictionary for scrambling
DICT_FILE="/var/lib/encrypted-execution/token-map.json"

if [[ "$1" == apache2* ]] || [ "$1" = 'php-fpm' ]; then
	uid="$(id -u)"
	gid="$(id -g)"
	if [ "$uid" = '0' ]; then
		case "$1" in
			apache2*)
				user="${APACHE_RUN_USER:-www-data}"
				group="${APACHE_RUN_GROUP:-www-data}"

				# strip off any '#' symbol ('#1000' is valid syntax for Apache)
				pound='#'
				user="${user#$pound}"
				group="${group#$pound}"
				;;
			*) # php-fpm
				user='www-data'
				group='www-data'
				;;
		esac
	else
		user="$uid"
		group="$gid"
	fi

	# Ensure /wordpress directory exists
	if [ ! -d "$WORDPRESS_SOURCE" ]; then
		echo >&2 "Creating WordPress mount directory: $WORDPRESS_SOURCE"
		mkdir -p "$WORDPRESS_SOURCE"
		if [ "$uid" = '0' ]; then
			chown "$user:$group" "$WORDPRESS_SOURCE"
		fi
	fi

	# Check if WordPress is already in the source directory
	if [ ! -e "$WORDPRESS_SOURCE/index.php" ] && [ ! -e "$WORDPRESS_SOURCE/wp-includes/version.php" ]; then
		# WordPress not found in source - auto-populate from /usr/src/wordpress
		echo >&2 "WordPress not found in $WORDPRESS_SOURCE - copying now..."

		cd "$WORDPRESS_SOURCE"

		if [ "$uid" = '0' ] && [ "$(stat -c '%u:%g' .)" = '0:0' ]; then
			chown "$user:$group" .
		fi

		if [ -n "$(find -mindepth 1 -maxdepth 1 -not -name wp-content)" ]; then
			echo >&2 "WARNING: $WORDPRESS_SOURCE is not empty! (copying anyhow)"
		fi

		sourceTarArgs=(
			--create
			--file -
			--directory /usr/src/wordpress
			--owner "$user" --group "$group"
		)
		targetTarArgs=(
			--extract
			--file -
		)
		if [ "$uid" != '0' ]; then
			# avoid "tar: .: Cannot utime: Operation not permitted" and "tar: .: Cannot change mode to rwxr-xr-x: Operation not permitted"
			targetTarArgs+=( --no-overwrite-dir )
		fi

		# loop over "pluggable" content in the source, and if it already exists in the destination, skip it
		# https://github.com/docker-library/wordpress/issues/506
		for contentPath in \
			/usr/src/wordpress/.htaccess \
			/usr/src/wordpress/wp-content/*/*/ \
		; do
			contentPath="${contentPath%/}"
			[ -e "$contentPath" ] || continue
			contentPath="${contentPath#/usr/src/wordpress/}" # "wp-content/plugins/akismet", etc.
			if [ -e "$WORDPRESS_SOURCE/$contentPath" ]; then
				echo >&2 "WARNING: '$WORDPRESS_SOURCE/$contentPath' exists! (not copying the WordPress version)"
				sourceTarArgs+=( --exclude "./$contentPath" )
			fi
		done

		tar "${sourceTarArgs[@]}" . | tar "${targetTarArgs[@]}"
		echo >&2 "Complete! WordPress has been successfully copied to $WORDPRESS_SOURCE"
	fi

	# Now handle the SCRAMBLE_ON_START logic
	SCRAMBLE_ON_START="${SCRAMBLE_ON_START:-false}"

	if [ "$SCRAMBLE_ON_START" = "true" ] || [ "$SCRAMBLE_ON_START" = "1" ]; then
		echo >&2 "SCRAMBLE_ON_START is enabled - deep copying and scrambling WordPress files..."

		# Remove existing target if it exists
		if [ -e "$WORDPRESS_TARGET" ]; then
			rm -rf "$WORDPRESS_TARGET"
		fi

		# Deep copy WordPress files
		echo >&2 "Copying $WORDPRESS_SOURCE to $WORDPRESS_TARGET..."
		cp -a "$WORDPRESS_SOURCE/." "$WORDPRESS_TARGET/"

		# Check if scrambling dictionary exists, generate if needed
		if [ ! -f "$DICT_FILE" ]; then
			echo >&2 "Scrambling dictionary not found - generating now..."
			echo >&2 "This will scramble PHP's parser and generate the token dictionary"
			echo >&2 ""

			# Ensure dictionary directory exists
			mkdir -p "$(dirname "$DICT_FILE")"

			# Run the PHP scrambler to generate the dictionary
			ENCRYPTED_EXECUTION_PATH=${ENCRYPTED_EXECUTION_PATH:-/usr/local/encrypted-execution}
			PHP_SRC_PATH=${PHP_SRC_PATH:-/usr/src/php}

			if [ -x "$ENCRYPTED_EXECUTION_PATH/run-scrambler.sh" ]; then
				echo >&2 "Running PHP token scrambler to generate dictionary..."
				echo >&2 "NOTE: PHP will NOT be recompiled yet - transforming WordPress files first"
				echo >&2 ""
				export PHP_SRC_PATH
				"$ENCRYPTED_EXECUTION_PATH/run-scrambler.sh" || {
					echo >&2 "ERROR: Failed to run scrambler"
					exit 1
				}
				echo >&2 ""

				echo >&2 "Dictionary generated successfully at $DICT_FILE"
				echo >&2 ""
			else
				echo >&2 "ERROR: Scrambler not found at $ENCRYPTED_EXECUTION_PATH/run-scrambler.sh"
				echo >&2 "ERROR: Cannot generate scrambling dictionary"
				echo >&2 "ERROR: This is a critical security requirement - failing fast"
				exit 1
			fi
		fi

		# Verify dictionary exists before proceeding
		if [ ! -f "$DICT_FILE" ]; then
			echo >&2 "ERROR: Dictionary file still not found at $DICT_FILE after generation attempt"
			echo >&2 "ERROR: Cannot proceed without scrambling dictionary"
			echo >&2 "ERROR: This is a critical security requirement - failing fast"
			exit 1
		fi

		echo >&2 "Scrambling PHP files using dictionary: $DICT_FILE"

		# CRITICAL: Save vanilla PHP binary before first recompilation
		# The transformer needs vanilla PHP to run, but we're about to recompile PHP
		if [ ! -f "/usr/local/bin/php-vanilla" ]; then
			echo >&2 "Saving vanilla PHP binary for transformer..."
			cp "/usr/local/bin/php" "/usr/local/bin/php-vanilla"
			chmod +x "/usr/local/bin/php-vanilla"
		fi

		# Track scrambling failures
		SCRAMBLE_FAILURES=0
		SCRAMBLE_SUCCESS=0

		# Find all .php files and transform them
		# IMPORTANT: Use php-vanilla to run transformer, not the potentially-recompiled php
		find "$WORDPRESS_TARGET" -type f -name "*.php" | while read -r phpfile; do
			# Create a temporary file for the transformed content
			tmpfile="${phpfile}.scrambled.tmp"

			# Transform the PHP file using token-aware transformer with VANILLA PHP
			# Capture both stdout and stderr for detailed error logging
			transform_output=$(/usr/local/bin/php-vanilla /usr/local/bin/token-aware-transformer.php "$phpfile" "$tmpfile" "$DICT_FILE" 2>&1)
			transform_exit=$?

			if [ $transform_exit -eq 0 ]; then
				# Replace original with scrambled version
				mv "$tmpfile" "$phpfile"
				SCRAMBLE_SUCCESS=$((SCRAMBLE_SUCCESS + 1))
			else
				# Scrambling failure is critical - exit immediately with detailed error info
				echo >&2 "=========================================="
				echo >&2 "ERROR: Failed to transform file: $phpfile"
				echo >&2 "Exit code: $transform_exit"
				echo >&2 "=========================================="
				echo >&2 "Transformer output:"
				echo >&2 "$transform_output"
				echo >&2 "=========================================="
				echo >&2 "ERROR: This is a critical failure - cannot continue"
				rm -f "$tmpfile"
				exit 1
			fi
		done

		# Verify at least some files were scrambled
		TOTAL_PHP_FILES=$(find "$WORDPRESS_TARGET" -type f -name "*.php" | wc -l)
		echo >&2 "Successfully scrambled PHP files in $WORDPRESS_TARGET"
		echo >&2 "Total PHP files processed: $TOTAL_PHP_FILES"
		echo >&2 ""

		# Now recompile PHP with scrambled tokens so it can execute the scrambled code
		echo >&2 "Recompiling PHP interpreter with scrambled tokens..."
		echo >&2 "This allows PHP to execute the scrambled WordPress files"
		echo >&2 ""

		if [ -x "$ENCRYPTED_EXECUTION_PATH/recompile-php.sh" ]; then
			"$ENCRYPTED_EXECUTION_PATH/recompile-php.sh" || {
				echo >&2 "ERROR: Failed to recompile PHP"
				exit 1
			}
			echo >&2 ""
			echo >&2 "PHP recompilation complete!"
			echo >&2 "WordPress files and PHP interpreter are now both scrambled"
			echo >&2 ""
		else
			echo >&2 "ERROR: recompile-php.sh not found"
			echo >&2 "ERROR: PHP must be recompiled to execute scrambled code"
			exit 1
		fi

		# Ensure correct ownership
		if [ "$uid" = '0' ]; then
			chown -R "$user:$group" "$WORDPRESS_TARGET"
		fi

	else
		echo >&2 "SCRAMBLE_ON_START is disabled - symlinking WordPress files..."

		# Remove existing target if it's not already a symlink to the right place
		if [ -e "$WORDPRESS_TARGET" ] && [ ! -L "$WORDPRESS_TARGET" ]; then
			rm -rf "$WORDPRESS_TARGET"
		elif [ -L "$WORDPRESS_TARGET" ] && [ "$(readlink -f "$WORDPRESS_TARGET")" != "$WORDPRESS_SOURCE" ]; then
			rm -f "$WORDPRESS_TARGET"
		fi

		# Create symlink if it doesn't exist
		if [ ! -e "$WORDPRESS_TARGET" ]; then
			echo >&2 "Creating symlink: $WORDPRESS_TARGET -> $WORDPRESS_SOURCE"
			ln -s "$WORDPRESS_SOURCE" "$WORDPRESS_TARGET"
		fi
	fi

	# Generate wp-config.php if needed
	cd "$WORDPRESS_TARGET"

	wpEnvs=( "${!WORDPRESS_@}" )
	if [ ! -s wp-config.php ] && [ "${#wpEnvs[@]}" -gt 0 ]; then
		for wpConfigDocker in \
			wp-config-docker.php \
			/usr/src/wordpress/wp-config-docker.php \
		; do
			if [ -s "$wpConfigDocker" ]; then
				echo >&2 "No 'wp-config.php' found in $WORDPRESS_TARGET, but 'WORDPRESS_...' variables supplied; copying '$wpConfigDocker' (${wpEnvs[*]})"
				# using "awk" to replace all instances of "put your unique phrase here" with a properly unique string (for AUTH_KEY and friends to have safe defaults if they aren't specified with environment variables)
				awk '
					/put your unique phrase here/ {
						cmd = "head -c1m /dev/urandom | sha1sum | cut -d\\  -f1"
						cmd | getline str
						close(cmd)
						gsub("put your unique phrase here", str)
					}
					{ print }
				' "$wpConfigDocker" > wp-config.php
				if [ "$uid" = '0' ]; then
					# attempt to ensure that wp-config.php is owned by the run user
					# could be on a filesystem that doesn't allow chown (like some NFS setups)
					chown "$user:$group" wp-config.php || true
				fi
				break
			fi
		done
	fi
fi

exec "$@"
