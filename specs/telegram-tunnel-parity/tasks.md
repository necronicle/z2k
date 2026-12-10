# Telegram tunnel parity tasks

- [x] T001 Add loopback regression coverage for FIN and WINDOW. R1–R2.
- [x] T002 Implement session-bound writes, WINDOW failure handling and FIN response grace. R1–R2.
- [x] T003 Cover DC map and route separation, including primary fallback. R3–R4.
- [x] T004 Implement the auxiliary session and DC map refresh. R3–R4.
- [x] T005 Run tests and router builds, and record evidence. R5.

## Evidence for the initial transport implementation

- R1 | `TestWindowWriteFailurePreservesCredit`, `TestWindowGrantedAfterHalfConsumed` and `TestCreditBlocksSendUntilWindow` passed.
- R2 | `TestRelayResponseAfterPhoneFIN` failed before the fix because the client sent CLOSE immediately, then passed with the fix.
- R3 | `TestTelegramGeneralTunnelRouting` used two v2 sessions with one installation identity. Media stayed live during auxiliary failure, and a new chat connection used the primary session.
- R4 | `TestTelegramDCMap` passed. A missing or expired local map uses the D2K fallback of 149.154.167.50:443.
- R5 | Go 1.25.13 client suite passed with the race detector. The server suite passed. The release build recipes produced all eight Linux architecture binaries with an empty embedded secret. The ARM64 and MIPSel QEMU guests ran the corresponding client binary and passed the Telegram integration tests with a local relay. Logs and binaries are under `/Library/Zapret2/artifacts/z2k-telegram-tunnel-parity/`.

The initial transport tests used a local simulated relay. Physical Keenetic forwarding remains unverified.

## Local DC map

- [x] T006 Verify local classification, persistence, startup reload and failure behavior. R6–R7.
- [x] T007 Build and verify local MTProto refresh. R6–R7.

- R6 | `TestLiveTelegramLocalDCMap` fetched seven general IPv4 addresses from Telegram through an isolated loopback instance of the real Z2K relay. The result was reloaded from disk.
- R7 | `TestTelegramDCMapRefreshAndReload` verified the map filters, reload after writing, expiry, and preservation of the previous map on network or validation failure.

The final Go 1.25.13 race suite passed. The final client built for all eight Linux architectures. The cache and tunnel tests passed in the ARM64 and MIPSel Linux guests. The live Telegram test also passed with the race detector. Current binaries and test logs are under `/Library/Zapret2/artifacts/z2k-telegram-local-dc-map/`.

## Keenetic canary

On 2026-12-10, the ARM64 test client ran on the owner's physical Keenetic in a temporary directory. Both v2 TLS sessions authenticated with the existing identity through the relay path already in use by D2K. The client fetched seven general IPv4 addresses from Telegram and reloaded the saved map. It sent concurrent MTProto probes through the ordinary and media sessions, and both Telegram endpoints returned the expected response. The D2K Telegram PID, start time and connected status matched before and after. The temporary router files were removed. The test used the client's stream-routing entry point. Telegram app behavior and LAN interception were outside this run. See `/Library/Zapret2/artifacts/z2k-telegram-local-dc-map/keenetic-canary.log`.
