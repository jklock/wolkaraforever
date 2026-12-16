# Security

> Verified: 2026-11-21 · Source: `8375cbb`

Report a vulnerability privately by email to `vk@tolkara.org` or through GitHub’s private vulnerability reporting for this repository. Do not open a public issue for a security problem.

Include the affected version, a minimal reproduction, and relevant device/OS information. Redact account information, credentials, signing identities, provisioning profiles, pairing records, and device identifiers.

Security reports are in scope when they affect parser memory safety, pairing-key confidentiality, the private Developer-service route, debugger detachment before guest entry, Local-signing page verification, or execution-mode boundaries. Gameplay automation, integrity bypasses, and game-code modification are not supported project work.

The product layer preserves application allocator forwarding but removes the upstream
operator-delete heap-byte diagnostic. Setting `TOLKARA_OPERATOR_NEW_TRACE` cannot enable
heap inspection or allocation dumps in a prepared WolkaraForever build.
