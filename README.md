# WordPress with Encrypted-Execution PHP

## Maintained by: [Archis Gore](https://github.com/archisgore)

This is a specialized WordPress Docker image built on **Encrypted-Execution PHP**, providing parser-level protection through symbol scrambling while maintaining full WordPress compatibility.

### Based on Docker Official WordPress Image

This repository is based on the [Docker Official WordPress Image](https://github.com/docker-library/wordpress) maintained by the Docker Community. We extend our sincere thanks and credit to the Docker Community for creating and maintaining the excellent base WordPress image that this project builds upon.

**Upstream Repository:** https://github.com/docker-library/wordpress

## What Makes This Different?

This WordPress image uses [Encrypted-Execution PHP](https://github.com/encrypted-execution/php), which provides:

- **Symbol Scrambling**: PHP keywords and symbols can be scrambled at the parser level
- **Parser-Level Protection**: Makes PHP source code significantly harder to reverse engineer
- **Full Compatibility**: WordPress runs normally with all features intact
- **WordPress Extensions**: Pre-compiled with all required WordPress PHP extensions
  - mysqli, pdo_mysql (database)
  - gd (image manipulation with avif, freetype, jpeg, webp)
  - intl (internationalization)
  - bcmath (precision math)
  - exif (image metadata)
  - zip (plugin/theme installation)
  - imagick (advanced image processing)

## Quick Start

```bash
docker pull ghcr.io/encrypted-execution/wordpress:latest

docker run -d \
  -p 8080:80 \
  -e WORDPRESS_DB_HOST=mysql \
  -e WORDPRESS_DB_USER=wordpress \
  -e WORDPRESS_DB_PASSWORD=password \
  -e WORDPRESS_DB_NAME=wordpress \
  ghcr.io/encrypted-execution/wordpress:latest
```

### With MySQL

```bash
docker network create wordpress-net

docker run -d \
  --name mysql \
  --network wordpress-net \
  -e MYSQL_ROOT_PASSWORD=rootpass \
  -e MYSQL_DATABASE=wordpress \
  -e MYSQL_USER=wordpress \
  -e MYSQL_PASSWORD=password \
  mysql:8.0

docker run -d \
  --name wordpress \
  --network wordpress-net \
  -p 8080:80 \
  -e WORDPRESS_DB_HOST=mysql \
  -e WORDPRESS_DB_USER=wordpress \
  -e WORDPRESS_DB_PASSWORD=password \
  -e WORDPRESS_DB_NAME=wordpress \
  ghcr.io/encrypted-execution/wordpress:latest
```

Visit http://localhost:8080 to complete WordPress installation.

## Encryption Modes

### Non-Scrambled Mode (Default)

Runs with standard PHP (vanilla mode):
```bash
docker run -e SCRAMBLE_ON_START=false ...
```

### Scrambled Mode

Runs with encrypted/scrambled PHP for enhanced protection:
```bash
docker run -e SCRAMBLE_ON_START=true ...
```

## Architecture

This image uses a layered architecture:

1. **Base**: `encrypted-php8.5-apache-debian` - Core PHP with encryption support
2. **WordPress PHP Base**: `wordpress-php8.5-apache` - Adds WordPress extensions
3. **WordPress**: Adds WordPress 6.9 and configuration

## Supported Versions

- **WordPress**: 6.9
- **PHP**: 8.5.2
- **Variants**: Apache only (PHP 8.5)

## Building from Source

### Prerequisites

```bash
# Clone the repository
git clone https://github.com/encrypted-execution/wordpress.git
cd wordpress
```

### Build WordPress PHP Base Image

```bash
cd wordpress-php-base
./build.sh

# Or manually:
docker build -t ghcr.io/encrypted-execution/wordpress-php8.5-apache:latest .
```

### Build WordPress Image

```bash
cd latest/php8.5/apache
docker build -t wordpress-encrypted:latest .
```

## Testing

```bash
cd test
docker-compose up

# Visit http://localhost:8080
```

Test with scrambling enabled:
```yaml
# test/docker-compose.yml
services:
  wordpress:
    environment:
      SCRAMBLE_ON_START: "true"
```

## Environment Variables

### WordPress Configuration

Standard WordPress environment variables are supported:

- `WORDPRESS_DB_HOST` - MySQL host (default: mysql)
- `WORDPRESS_DB_USER` - MySQL user
- `WORDPRESS_DB_PASSWORD` - MySQL password
- `WORDPRESS_DB_NAME` - MySQL database name
- `WORDPRESS_TABLE_PREFIX` - Table prefix (default: wp_)
- `WORDPRESS_DEBUG` - Enable debug mode (default: empty/disabled)
- `WORDPRESS_CONFIG_EXTRA` - Additional PHP configuration

### Encrypted-Execution Settings

- `SCRAMBLE_ON_START` - Enable PHP symbol scrambling (true/false, default: false)

## Documentation

- [SOLUTION.md](SOLUTION.md) - Implementation details and architecture
- [TESTING_STATUS.md](TESTING_STATUS.md) - Testing documentation and results
- [ACTION_PLAN.md](ACTION_PLAN.md) - Development planning and roadmap

## Repository Structure

```
wordpress/
├── wordpress-php-base/          # WordPress PHP base image with extensions
│   ├── Dockerfile
│   └── build.sh
├── latest/php8.5/apache/        # WordPress 6.9 image
├── beta/php8.5/apache/          # Beta WordPress image
├── Dockerfile.template          # Template for generating Dockerfiles
├── versions.json                # Version configuration
├── apply-templates.sh           # Dockerfile generator
└── test/                        # Testing setup
    └── docker-compose.yml
```

## Contributing

This is a specialized fork for encrypted-execution. For contributions:

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Submit a pull request

For issues with the base WordPress functionality, please refer to the [upstream Docker WordPress repository](https://github.com/docker-library/wordpress).

For issues specific to encrypted-execution integration, please open an issue in this repository.

## Credits

### Maintainer

**Archis Gore**
- GitHub: [@archisgore](https://github.com/archisgore)
- Repository: [encrypted-execution/wordpress](https://github.com/encrypted-execution/wordpress)

### Acknowledgments

This project builds upon the excellent work of:

- **Docker Community** - For creating and maintaining the [Docker Official WordPress Image](https://github.com/docker-library/wordpress)
- **WordPress Community** - For the amazing WordPress CMS
- **PHP Community** - For the PHP language and ecosystem

We are grateful for the solid foundation provided by these communities, which made this encrypted-execution variant possible.

## License

This project inherits the license from the upstream Docker WordPress repository.

The encrypted-execution modifications are maintained separately and are subject to their own licensing terms.

## Links

- **This Repository**: https://github.com/encrypted-execution/wordpress
- **Encrypted-Execution PHP**: https://github.com/encrypted-execution/php
- **Upstream WordPress Image**: https://github.com/docker-library/wordpress
- **WordPress**: https://wordpress.org
- **Docker Hub (Upstream)**: https://hub.docker.com/_/wordpress/

## Support

For support with:
- **Encrypted-execution features**: Open an issue in this repository
- **WordPress functionality**: Refer to [WordPress Support](https://wordpress.org/support/)
- **Docker base image**: Refer to [Docker WordPress Issues](https://github.com/docker-library/wordpress/issues)

---

**Note**: This is a specialized WordPress image for encrypted-execution use cases. For standard WordPress deployments, we recommend using the [official WordPress Docker image](https://hub.docker.com/_/wordpress/).
