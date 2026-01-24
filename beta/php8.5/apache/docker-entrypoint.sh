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

		# Scramble PHP files if dictionary exists
		if [ -f "$DICT_FILE" ]; then
			echo >&2 "Scrambling PHP files using dictionary: $DICT_FILE"

			# Find all .php files and transform them
			find "$WORDPRESS_TARGET" -type f -name "*.php" | while read -r phpfile; do
				# Create a temporary file for the transformed content
				tmpfile="${phpfile}.scrambled.tmp"

				# Transform the PHP file
				if php /usr/local/bin/transform-php-file.php "$phpfile" "$tmpfile" "$DICT_FILE" 2>/dev/null; then
					# Replace original with scrambled version
					mv "$tmpfile" "$phpfile"
				else
					# If transformation fails, keep original and clean up temp file
					echo >&2 "WARNING: Failed to scramble $phpfile - keeping original"
					rm -f "$tmpfile"
				fi
			done

			echo >&2 "PHP files scrambled successfully!"
		else
			echo >&2 "WARNING: Dictionary file not found at $DICT_FILE - skipping scrambling"
			echo >&2 "PHP files copied but NOT scrambled"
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
