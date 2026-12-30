#!/usr/bin/env bash
# Creates an Apple Distribution certificate without a Mac. Runs on Linux, or in Git Bash on Windows.
#
#   1. ios_certificate.sh request
#      Upload the .certSigningRequest file to https://developer.apple.com/account/resources/certificates/add
#      as "Apple Distribution" and download the certificate
#   2. ios_certificate.sh pack distribution.cer
#      Writes the values for the repository secrets
#
# Files are kept in ~/immich-ios-signing, outside of the repository. Never commit or share them.
set -euo pipefail

# Git Bash would otherwise rewrite the certificate subject as a Windows path
export MSYS_NO_PATHCONV=1

dir="$HOME/immich-ios-signing"
key="$dir/distribution.key"

case "${1:-}" in
  request)
    if [ -e "$key" ]; then
      echo "$key already exists. Replacing it would make its certificate useless." >&2
      exit 1
    fi
    mkdir -p "$dir"
    cd "$dir"
    umask 077
    openssl req -new -newkey rsa:2048 -nodes -subj "/CN=Immich Multi/C=US" \
      -keyout distribution.key -out distribution.certSigningRequest
    echo "Upload $dir/distribution.certSigningRequest to Apple"
    ;;
  pack)
    cert="$(cd "$(dirname "${2:?Path to the .cer file from Apple is missing}")" && pwd)/$(basename "$2")"
    cd "$dir"
    umask 077
    openssl x509 -inform DER -in "$cert" -out distribution.pem

    if [ "$(openssl x509 -in distribution.pem -noout -pubkey)" != "$(openssl pkey -in distribution.key -pubout)" ]; then
      echo "This certificate was not made from the request in $dir" >&2
      exit 1
    fi

    openssl rand -hex 24 | tr -d '\r\n' > IOS_CERTIFICATE_PASSWORD.txt
    # The macOS keychain cannot import the default encryption of OpenSSL 3
    openssl pkcs12 -export -inkey distribution.key -in distribution.pem -out distribution.p12 \
      -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout file:IOS_CERTIFICATE_PASSWORD.txt
    openssl base64 -A -in distribution.p12 -out IOS_CERTIFICATE_P12.txt
    echo "Copy each file in $dir named IOS_*.txt into the repository secret of the same name"
    ;;
  *)
    echo "Usage: $0 request | pack <certificate.cer>" >&2
    exit 1
    ;;
esac
