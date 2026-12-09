#!/usr/bin/env sh
set -eu
mkdir -p certs
mkcert -install
mkcert -cert-file certs/localhost.pem -key-file certs/localhost-key.pem localhost 127.0.0.1 ::1
echo "CA root for curl --cacert: $(mkcert -CAROOT)/rootCA.pem"
