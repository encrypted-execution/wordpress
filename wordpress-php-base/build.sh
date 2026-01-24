#!/bin/bash
#
# Build and publish WordPress-enabled Encrypted-Execution PHP base image
#

set -euo pipefail

IMAGE_NAME="${IMAGE_NAME:-ghcr.io/encrypted-execution/encrypted-wordpress-php8.5-apache}"
TAG="${TAG:-latest}"

echo "Building WordPress-enabled Encrypted-Execution PHP 8.5..."
echo "Image: ${IMAGE_NAME}:${TAG}"

docker build -t "${IMAGE_NAME}:${TAG}" .

echo ""
echo "✓ Build complete!"
echo ""
echo "To test the image:"
echo "  docker run --rm ${IMAGE_NAME}:${TAG} php -m | grep -E '(mysqli|gd|intl|bcmath|exif|zip|imagick)'"
echo ""
echo "To push the image:"
echo "  docker push ${IMAGE_NAME}:${TAG}"
echo ""
