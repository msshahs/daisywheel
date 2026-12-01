# Security

## Supported versions

Only the latest release gets security fixes.

## Reporting a vulnerability

Please use GitHub's private vulnerability reporting (Security › Report a vulnerability) rather than a public issue.
You should hear back within 7 days.

In scope: anything that lets Daisywheel read or write files the user didn't choose, escape the App Sandbox, modify an
original file, or reach the network. Crashes on malformed input files are also welcome.

## How releases are made

Releases are built from a tagged commit, signed with a Developer ID, notarized by Apple and published with a SHA-256
checksum. The app is sandboxed with four file entitlements and no network entitlement.
