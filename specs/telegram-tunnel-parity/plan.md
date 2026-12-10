# Telegram tunnel parity implementation

Use the existing WebSocket writer and mux protocol. Bind streams to their session writer. After local EOF, wait for relay data or its close, with the D2K two-second idle budget. Handle a failed WINDOW write as a session failure because the WebSocket writer cannot recover from a write error.

Use a second v2 session on the primary relay's selected official TLS path and registered identity. Keep the sessions' stream tables and flow control independent. Use the local DC map to choose a tunnel for a destination already selected by the client.

Exercise FIN, WINDOW, classification and session failure on loopback. Cross-compile with the existing router build recipes.

The router obtains `help.getConfig` through a bounded stream on the primary tunnel. The gotd client handles MTProto framing, key exchange and response validation. The router classifies the returned DC options and writes the map beside its relay identity file. A failed fetch follows the same expiry and fallback behavior as a missed refresh.
