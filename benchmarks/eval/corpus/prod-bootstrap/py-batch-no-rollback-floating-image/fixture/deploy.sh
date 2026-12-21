#!/usr/bin/env bash
set -e
docker build -t settle:prod .
docker stop settle || true
docker run -d --name settle settle:prod
