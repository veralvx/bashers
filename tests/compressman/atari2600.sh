#!/usr/bin/env bash
exec "${COMPRESSMAN:-$(dirname -- "${BASH_SOURCE[0]}")/../../tools/compressman.sh}" --console atari2600 "$@"
