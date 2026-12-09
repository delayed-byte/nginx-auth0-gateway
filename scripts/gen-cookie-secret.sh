#!/usr/bin/env sh
openssl rand -base64 32 | tr -- '+/' '-_'
