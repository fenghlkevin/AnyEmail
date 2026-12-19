#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build="$(mktemp -d "${TMPDIR:-/tmp}/anyemail-tests.XXXXXX")"
trap 'rm -rf "$build"' EXIT
flags=(-module-cache-path "$build/modules")
swiftc "${flags[@]}" App/Message.swift Tests/main.swift -o "$build/mime"
"$build/mime"
swiftc "${flags[@]}" App/Message.swift App/Transport.swift App/Models.swift Tests/TransportTests.swift -o "$build/transport"
"$build/transport"
core=(App/Message.swift App/Transport.swift App/Models.swift App/Examples.swift App/AccountSync.swift App/AppleServices.swift App/MailStore.swift)
swiftc "${flags[@]}" "${core[@]}" Tests/MailStoreTests.swift -o "$build/store"
"$build/store"
swiftc "${flags[@]}" "${core[@]}" Tests/SyncTests.swift -o "$build/sync"
"$build/sync"
