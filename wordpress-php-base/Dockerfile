#
# WordPress-Enabled Encrypted-Execution PHP 8.5
#
# This image extends the encrypted-execution PHP 8.5 image with WordPress-required
# PHP extensions. It maintains all encryption/scrambling capabilities while adding
# the necessary extensions for WordPress functionality.
#

FROM ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest

# Install WordPress-required PHP extension dependencies and compile as shared modules
RUN set -ex; \
	\
	savedAptMark="$(apt-mark showmanual)"; \
	\
	apt-get update; \
	apt-get install -y --no-install-recommends \
		# Dependencies for WordPress extensions
		libavif-dev \
		libfreetype6-dev \
		libicu-dev \
		libjpeg-dev \
		libmagickwand-dev \
		libpng-dev \
		libwebp-dev \
		libzip-dev \
	; \
	\
	# Navigate to preserved PHP source
	cd $PHP_SRC_PATH; \
	\
	# Build bcmath extension
	cd ext/bcmath; \
	phpize; \
	./configure; \
	make -j "$(nproc)"; \
	make install; \
	echo "extension=bcmath.so" > "$PHP_INI_DIR/conf.d/bcmath.ini"; \
	cd ../..; \
	\
	# Build exif extension
	cd ext/exif; \
	phpize; \
	./configure; \
	make -j "$(nproc)"; \
	make install; \
	echo "extension=exif.so" > "$PHP_INI_DIR/conf.d/exif.ini"; \
	cd ../..; \
	\
	# Build gd extension with image format support
	cd ext/gd; \
	phpize; \
	./configure \
		--with-avif \
		--with-freetype \
		--with-jpeg \
		--with-webp; \
	make -j "$(nproc)"; \
	make install; \
	echo "extension=gd.so" > "$PHP_INI_DIR/conf.d/gd.ini"; \
	cd ../..; \
	\
	# Build intl extension
	cd ext/intl; \
	phpize; \
	./configure; \
	make -j "$(nproc)"; \
	make install; \
	echo "extension=intl.so" > "$PHP_INI_DIR/conf.d/intl.ini"; \
	cd ../..; \
	\
	# Build mysqli extension
	cd ext/mysqli; \
	phpize; \
	./configure --with-mysqli=mysqlnd; \
	make -j "$(nproc)"; \
	make install; \
	echo "extension=mysqli.so" > "$PHP_INI_DIR/conf.d/mysqli.ini"; \
	cd ../..; \
	\
	# Build pdo_mysql extension
	cd ext/pdo_mysql; \
	phpize; \
	./configure --with-pdo-mysql=mysqlnd; \
	make -j "$(nproc)"; \
	make install; \
	echo "extension=pdo_mysql.so" > "$PHP_INI_DIR/conf.d/pdo_mysql.ini"; \
	cd ../..; \
	\
	# Build zip extension
	cd ext/zip; \
	phpize; \
	./configure; \
	make -j "$(nproc)"; \
	make install; \
	echo "extension=zip.so" > "$PHP_INI_DIR/conf.d/zip.ini"; \
	cd ../..; \
	\
	# Install imagick via PECL
	# https://pecl.php.net/package/imagick
	pecl install imagick-3.8.1; \
	echo "extension=imagick.so" > "$PHP_INI_DIR/conf.d/imagick.ini"; \
	\
	# Verify extensions load correctly
	out="$(php -r 'exit(0);')"; \
	[ -z "$out" ]; \
	err="$(php -r 'exit(0);' 3>&1 1>&2 2>&3)"; \
	[ -z "$err" ]; \
	\
	extDir="$(php -r 'echo ini_get("extension_dir");')"; \
	[ -d "$extDir" ]; \
	\
	# Clean up build dependencies
	apt-mark auto '.*' > /dev/null; \
	apt-mark manual $savedAptMark; \
	ldd "$extDir"/*.so \
		| awk '/=>/ { so = $(NF-1); if (index(so, "/usr/local/") == 1) { next }; gsub("^/(usr/)?", "", so); printf "*%s\n", so }' \
		| sort -u \
		| xargs -r dpkg-query --search \
		| cut -d: -f1 \
		| sort -u \
		| xargs -rt apt-mark manual; \
	\
	apt-get purge -y --auto-remove -o APT::AutoRemove::RecommendsImportant=false; \
	rm -rf /var/lib/apt/lists/*; \
	\
	# Verify all extensions are loadable
	! { ldd "$extDir"/*.so | grep 'not found'; }; \
	err="$(php --version 3>&1 1>&2 2>&3)"; \
	[ -z "$err" ]; \
	\
	# Verify WordPress extensions are present
	php -m | grep -q mysqli; \
	php -m | grep -q gd; \
	php -m | grep -q intl; \
	php -m | grep -q bcmath; \
	php -m | grep -q exif; \
	php -m | grep -q zip; \
	php -m | grep -q imagick

# Install runtime scrambling tools for encrypted-execution
# These tools enable runtime token scrambling and PHP recompilation
RUN mkdir -p /usr/local/encrypted-execution /var/lib/encrypted-execution

# Copy scrambler binary
COPY php-scrambler /usr/local/bin/php-scrambler

# Copy transform scripts (both PHP and Python versions)
COPY scripts/transform-php-file.php /usr/local/bin/transform-php-file.php
COPY scripts/transform-php.py /usr/local/bin/transform-php.py

# Copy runtime scripts
COPY scripts/run-scrambler.sh /usr/local/encrypted-execution/run-scrambler.sh
COPY scripts/recompile-php.sh /usr/local/encrypted-execution/recompile-php.sh
COPY scripts/install-pear-scrambled.sh /usr/local/encrypted-execution/install-pear-scrambled.sh

# Ensure all scripts are executable
RUN chmod +x /usr/local/bin/php-scrambler \
    /usr/local/bin/transform-php-file.php \
    /usr/local/bin/transform-php.py \
    /usr/local/encrypted-execution/run-scrambler.sh \
    /usr/local/encrypted-execution/recompile-php.sh \
    /usr/local/encrypted-execution/install-pear-scrambled.sh

# Metadata
LABEL maintainer="Encrypted Execution <info@encrypted-execution.com>"
LABEL description="Encrypted-Execution PHP 8.5 with WordPress extensions"
LABEL version="8.5-wordpress"

# Display loaded modules on startup (for debugging)
RUN php -m > /tmp/php-modules.txt

# The encrypted-execution entrypoint and CMD are inherited
# ENTRYPOINT and CMD from base image handle encryption/scrambling
