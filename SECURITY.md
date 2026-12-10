# Security

## Scope

This repository contains a client for a third-party server (fnOS). Issues in
fnOS itself are out of scope here; report those to its vendor. In scope:
credential handling in this app, the loopback stream proxy, and anything that
could leak a user's session or media.

## Reporting

Use GitHub's private security advisory for this repository. Do not open a public
issue containing a working cookie, token, internal hostname, or personal data.

## The signing constants are not credentials

`Signer.swift` uses two constants that ship in fnOS's own public web bundle
(the web client's signing key and API key). They are supplied at build time
through `tools/setup-signer-key.sh` and are not committed. Possessing them
does not grant access to any server: requests still need a valid `osrt` + `ost`
session cookie. See `docs/api-notes.md`.

## What the app stores

Session cookies and, for native login, the password used to obtain them, go to
the macOS/tvOS keychain (`SessionVault`). Nothing is sent anywhere except the
server the user typed. There is no telemetry and no analytics.

## Interface stability

This is a reverse-engineered client. Endpoints and constants can change without
notice; a security report is evaluated against the client as shipped, not as a
protocol specification.
