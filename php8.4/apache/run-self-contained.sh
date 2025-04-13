#!/bin/bash

MODE=$1
echo "Running under mode: $MODE"
image="ghcr.io/encrypted-execution/encrypted-wordpress"
echo "$(date) Obtaining current git sha for tagging the docker image"
headsha=$(git rev-parse --verify HEAD)
php_version=apache-8.0


arch_name="$(uname -m)"
 
if [ "${arch_name}" = "x86_64" ]; then
    echo "Running on x86_64."
elif [ "${arch_name}" = "arm64" ]; then
    echo "Running on ARM. Adding platform to docker command."
    platform="--platform linux/amd64"
else
    echo "Unknown architecture: ${arch_name}"
    exit 1
fi

docker run $platform --name mysql-host -e MYSQL_ROOT_PASSWORD=qwerty -d mysql:8.0
docker run $platform --rm -e MODE=$MODE -e CONTAINER_ADDRESS="http://localhost:80" --name wordpress -v $PWD/wordpress:/wordpress  --link mysql-host:mysql -p 8000:80  $image:$php_version-$headsha
