/// Realtime timings. Not exported: tests shorten them; applications have no reason to.
library;

/// How often a connection refreshes its server-side TTL. Core drops a connection's
/// subscriptions 120 s after the last heartbeat (`RealtimeSubscriptionManager`), and its
/// docs ask for one every ~60 s.
Duration realtimeHeartbeatInterval = const Duration(seconds: 60);

/// How long to wait for the transport to acknowledge `pusher:subscribe` with
/// `pusher_internal:subscription_succeeded`.
Duration realtimeSubscribeTimeout = const Duration(seconds: 15);
