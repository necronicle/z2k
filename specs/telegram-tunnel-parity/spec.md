# Telegram tunnel parity with D2K

- R1. Preserve v2 receive credit and close a failed WebSocket write explicitly.
- R2. Deliver the response after a local TCP FIN while bytes continue to flow.
- R3. On the official v2 TLS relay, send ordinary Telegram IPv4 DC traffic through a second authenticated tunnel and use the primary tunnel when the second is unavailable. Keep media on the primary tunnel.
- R4. Apply the D2K classification rules to the router’s local Telegram DC map, including the fallback address and expiry.
- R5. Build the client for supported router targets and verify the changed behavior against a local relay without installing Z2K on the router.

## Router-owned DC map

- R6. Obtain the public Telegram configuration over MTProto on the router. Refresh it through the active relay so it works when direct Telegram access fails.
- R7. Read the last valid map at startup and replace it atomically on successful refresh. Ignore expired or malformed maps and keep the prior valid map on refresh failure.
