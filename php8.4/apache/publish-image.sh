#!/bin/bash

image="ghcr.io/encrypted-execution/encrypted-wordpress"

echo "$(date) Obtaining current git sha for tagging the docker image"
headsha=$(git rev-parse --verify HEAD)

echo "Copying scripts into current directory for docker build context..."
cp -nRp ../../scripts .

PHP_VERSION=8.4

docker build -t ${image}:apache-${PHP_VERSION}-${headsha} .
docker tag ${image}:apache-${PHP_VERSION}-${headsha} ${image}:apache-${PHP_VERSION}
docker tag ${image}:apache-${PHP_VERSION}-${headsha} ${image}:latest

if [[ "$1" == "-p" ]]; then
        docker push ${image}:apache-${PHP_VERSION}-${headsha}
        docker push ${image}:apache-${PHP_VERSION}
        docker push ${image}:latest
fi
if [[ "$1" == "-g" ]]; then
        echo "Pushing to Github Container Repository"

        # Push specific sha
        docker tag ${image}:apache-${PHP_VERSION}-${headsha} ghcr.io/${image}:apache-${PHP_VERSION}-${headsha}
        docker push ghcr.io/${image}:apache-${PHP_VERSION}-${headsha}

        # push latest
        docker tag ${image}:apache-${PHP_VERSION}-${headsha} ghcr.io/${image}:apache-${PHP_VERSION}
        docker push ghcr.io/${image}:apache-${PHP_VERSION}
fi

echo "Removing temporary scripts"
rm -rf ./scripts
