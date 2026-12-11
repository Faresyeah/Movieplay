/**
 * Durable Object room event hub.
 * Authentication is performed by the Worker against the room's hashed bearer token
 * before the WebSocket upgrade is forwarded here. Clients cannot publish room state
 * through this socket; mutations continue through the authenticated REST endpoints.
 */
export class RoomHub {
  constructor(state, env) {
    this.state = state;
    this.env = env;
  }

  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname === '/connect') {
      if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
        return new Response('WebSocket upgrade required', { status: 426 });
      }
      const memberId = url.searchParams.get('memberId') || '';
      if (!memberId) return new Response('memberId required', { status: 400 });
      const pair = new WebSocketPair();
      const [client, server] = Object.values(pair);
      this.state.acceptWebSocket(server);
      server.serializeAttachment({ memberId, connectedAt: Date.now() });
      return new Response(null, { status: 101, webSocket: client });
    }

    if (url.pathname === '/broadcast' && request.method === 'POST') {
      let event;
      try { event = await request.json(); } catch (_) { return new Response('invalid JSON', { status: 400 }); }
      const payload = JSON.stringify({ ...event, serverTs: Date.now() });
      let sent = 0;
      for (const socket of this.state.getWebSockets()) {
        try { socket.send(payload); sent += 1; } catch (_) { try { socket.close(1011, 'send failed'); } catch (_) {} }
      }
      return Response.json({ ok: true, sent });
    }
    return new Response('not found', { status: 404 });
  }

  webSocketMessage(socket, message) {
    // Heartbeats only. State/chat/admin mutations remain REST-authenticated.
    try {
      const msg = JSON.parse(String(message));
      if (msg.type === 'ping') socket.send(JSON.stringify({ type: 'pong', ts: Date.now() }));
    } catch (_) {}
  }

  webSocketClose() {}
  webSocketError() {}
}
