import { RoomHub } from './room-hub.js';
export { RoomHub };

/**
 * AlphaFlix Watch Party Worker.
 * The ROOMS binding must be a Cloudflare KV namespace.
 * Every room member receives a random bearer token; only its SHA-256 digest is stored.
 */
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, '') || '/';
    if (request.method === 'OPTIONS') {
      return new Response(null, { headers: cors() });
    }

    try {
      if (!env.ROOMS) throw httpError('ROOMS binding is not configured', 503);
      // Authenticated WebSocket fan-out; Durable Object is one channel per room.
      if (path === '/ws' && request.method === 'GET') {
        return await connectRoomSocket(request, env, url);
      }
      if (path === '/room/create' && request.method === 'POST') {
        return json(await createRoom(env, await request.json()));
      }
      if (path === '/room/join' && request.method === 'POST') {
        return json(await joinRoom(env, await request.json(), request));
      }
      if (path === '/room/state' && request.method === 'POST') {
        return json(await hostState(env, await request.json(), request));
      }
      if (path === '/room/poll' && request.method === 'GET') {
        return json(await poll(
          env,
          url.searchParams.get('code'),
          url.searchParams.get('memberId'),
          request,
        ));
      }
      if (path === '/room/chat' && request.method === 'POST') {
        return json(await chat(env, await request.json(), request));
      }
      if (path === '/room/action' && request.method === 'POST') {
        return json(await action(env, await request.json(), request));
      }
      if (path === '/room/leave' && request.method === 'POST') {
        return json(await leaveRoom(env, await request.json(), request));
      }
      return json({ ok: true, service: 'alphaflix-rooms' });
    } catch (error) {
      return json(
        { error: String(error.message || error) },
        Number(error.status) || 400,
      );
    }
  },
};

async function connectRoomSocket(request, env, url) {
  if (!env.ROOM_HUB) throw httpError('ROOM_HUB Durable Object binding is missing', 503);
  if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
    throw httpError('WebSocket upgrade required', 426);
  }
  const code = normalizeCode(url.searchParams.get('code'));
  const memberId = String(url.searchParams.get('memberId') || '');
  const loaded = await load(env, code);
  if (!loaded) throw httpError('room not found', 404);
  await authorize(loaded.room, request, memberId);
  const id = env.ROOM_HUB.idFromName(code);
  const stub = env.ROOM_HUB.get(id);
  const target = new URL('https://room-hub/connect');
  target.searchParams.set('code', code);
  target.searchParams.set('memberId', memberId);
  return stub.fetch(new Request(target, request));
}

async function broadcast(env, code, event) {
  if (!env.ROOM_HUB) return;
  try {
    const id = env.ROOM_HUB.idFromName(normalizeCode(code));
    const stub = env.ROOM_HUB.get(id);
    await stub.fetch('https://room-hub/broadcast', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(event),
    });
  } catch (error) {
    // Realtime fan-out is best-effort; HTTP APIs remain the recovery path.
    console.error('room broadcast failed', error);
  }
}

function publicRoom(room) {
  return {
    code: room.code,
    title: room.title,
    position: room.position,
    playing: room.playing,
    speed: room.speed,
    hostTs: room.hostTs,
    members: room.members.map(({ id, name, host, muted }) => ({ id, name, host, muted })),
  };
}

function cors() {
  return {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'GET,POST,OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type,Authorization',
    'Access-Control-Max-Age': '86400',
  };
}

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      ...cors(),
    },
  });
}

function httpError(message, status = 400) {
  const error = new Error(message);
  error.status = status;
  return error;
}

function cleanText(value, fallback = '', maxLength = 120) {
  const text = String(value ?? fallback).trim();
  return text.slice(0, maxLength) || fallback;
}

function normalizeCode(value) {
  const code = String(value || '').trim().toUpperCase();
  if (!/^[A-Z0-9]{6,12}$/.test(code)) throw httpError('invalid room code');
  return code;
}

function randomHex(bytesCount) {
  const bytes = new Uint8Array(bytesCount);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (value) => value.toString(16).padStart(2, '0')).join('');
}

function randomCode() {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  const bytes = new Uint8Array(8);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (value) => alphabet[value % alphabet.length]).join('');
}

async function digestToken(token) {
  const bytes = new TextEncoder().encode(token);
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(digest), (value) =>
    value.toString(16).padStart(2, '0'),
  ).join('');
}

function sameString(left, right) {
  if (typeof left !== 'string' || typeof right !== 'string' || left.length !== right.length) {
    return false;
  }
  let difference = 0;
  for (let index = 0; index < left.length; index += 1) {
    difference |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return difference === 0;
}

async function load(env, rawCode) {
  const code = normalizeCode(rawCode);
  const key = `room:${code}`;
  const raw = await env.ROOMS.get(key);
  if (!raw) return null;
  let room;
  try {
    room = JSON.parse(raw);
  } catch (_) {
    throw httpError('invalid room data', 500);
  }
  return { key, room };
}

async function save(env, key, room) {
  room.updatedAt = Date.now();
  await env.ROOMS.put(key, JSON.stringify(room), { expirationTtl: 60 * 60 * 6 });
}

async function authorize(room, request, memberId) {
  const id = String(memberId || '').trim();
  if (!id || room.kicks?.[id]) throw httpError('not a room member', 403);
  const member = room.members.find((entry) => entry.id === id);
  const expected = room.memberTokens?.[id];
  const authorization = request.headers.get('Authorization') || '';
  const token = authorization.startsWith('Bearer ')
    ? authorization.slice('Bearer '.length).trim()
    : '';
  if (!member || !expected || !token) throw httpError('unauthorized', 403);
  const actual = await digestToken(token);
  if (!sameString(expected, actual)) throw httpError('unauthorized', 403);
  return member;
}

function roomSummary(room, memberId, memberToken = undefined) {
  return {
    code: room.code,
    memberId,
    ...(memberToken ? { memberToken } : {}),
    isHost: room.hostId === memberId,
    title: room.title,
    streamUrl: room.streamUrl,
    contentId: room.contentId,
    poster: room.poster,
  };
}

async function createRoom(env, body) {
  if (!body || typeof body !== 'object') throw httpError('invalid request');

  let code = '';
  let key = '';
  for (let attempt = 0; attempt < 5; attempt += 1) {
    code = randomCode();
    key = `room:${code}`;
    if (!(await env.ROOMS.get(key))) break;
    code = '';
  }
  if (!code) throw httpError('could not allocate room code', 503);

  const memberId = randomHex(16);
  const memberToken = randomHex(32);
  const room = {
    code,
    hostId: memberId,
    title: cleanText(body.title, 'Watch Party'),
    contentId: cleanText(body.contentId, '', 200),
    streamUrl: cleanText(body.streamUrl, '', 2048),
    poster: cleanText(body.poster, '', 2048),
    position: 0,
    playing: false,
    speed: 1,
    hostTs: Date.now(),
    members: [{
      id: memberId,
      name: cleanText(body.hostName, 'Host'),
      host: true,
      muted: false,
    }],
    memberTokens: { [memberId]: await digestToken(memberToken) },
    chat: [],
    kicks: {},
    createdAt: Date.now(),
  };

  await save(env, key, room);
  await broadcast(env, code, { type: 'room', room: publicRoom(room) });
  return {
    ...roomSummary(room, memberId, memberToken),
    joinUrl: `?code=${code}`,
    ok: true,
  };
}

async function joinRoom(env, body, request) {
  if (!body || typeof body !== 'object') throw httpError('invalid request');
  const loaded = await load(env, body.code);
  if (!loaded) throw httpError('الغرفة غير موجودة', 404);
  const { key, room } = loaded;

  const existingId = String(body.memberId || '').trim();
  if (existingId) {
    const member = await authorize(room, request, existingId);
    member.name = cleanText(body.name, member.name);
    await save(env, key, room);
    await broadcast(env, room.code, { type: 'members', members: publicRoom(room).members });
    return roomSummary(room, existingId);
  }

  const memberId = randomHex(16);
  const memberToken = randomHex(32);
  room.members.push({
    id: memberId,
    name: cleanText(body.name, 'Guest'),
    host: false,
    muted: false,
  });
  room.memberTokens[memberId] = await digestToken(memberToken);
  await save(env, key, room);
  await broadcast(env, room.code, { type: 'members', members: publicRoom(room).members });
  return roomSummary(room, memberId, memberToken);
}

async function hostState(env, body, request) {
  const loaded = await load(env, body.code);
  if (!loaded) throw httpError('room not found', 404);
  const { key, room } = loaded;
  const memberId = String(body.memberId || '');
  const member = await authorize(room, request, memberId);
  if (room.hostId !== memberId || !member.host) throw httpError('not host', 403);

  room.position = Math.max(0, Number(body.position) || 0);
  room.playing = !!body.playing;
  room.speed = Math.min(2, Math.max(0.25, Number(body.speed) || 1));
  room.hostTs = Number(body.ts) || Date.now();
  await save(env, key, room);
  await broadcast(env, room.code, {
    type: 'state', position: room.position, playing: room.playing,
    speed: room.speed, hostTs: room.hostTs, memberId,
  });
  return { ok: true };
}

async function poll(env, rawCode, rawMemberId, request) {
  const loaded = await load(env, rawCode);
  if (!loaded) throw httpError('room not found', 404);
  const { room } = loaded;
  const memberId = String(rawMemberId || '');
  if (room.kicks?.[memberId]) return { code: room.code, kicked: true };
  const me = await authorize(room, request, memberId);
  return {
    code: room.code,
    title: room.title,
    streamUrl: room.streamUrl,
    contentId: room.contentId,
    poster: room.poster,
    position: room.position,
    playing: room.playing,
    speed: room.speed,
    hostTs: room.hostTs,
    members: room.members.map(({ id, name, host, muted }) => ({ id, name, host, muted })),
    chat: room.chat.slice(-50),
    kicked: false,
    muted: !!me.muted,
    isHost: room.hostId === memberId,
  };
}

async function chat(env, body, request) {
  const loaded = await load(env, body.code);
  if (!loaded) throw httpError('room not found', 404);
  const { key, room } = loaded;
  const memberId = String(body.memberId || '');
  const member = await authorize(room, request, memberId);
  if (member.muted) throw httpError('muted', 403);
  const text = String(body.text || '').trim().slice(0, 300);
  if (!text) throw httpError('empty message');

  const message = { id: randomHex(8), memberId, name: member.name, text, ts: Date.now() };
  room.chat.push(message);
  if (room.chat.length > 100) room.chat = room.chat.slice(-80);
  await save(env, key, room);
  await broadcast(env, room.code, { type: 'chat', message });
  return { ok: true };
}

async function action(env, body, request) {
  const loaded = await load(env, body.code);
  if (!loaded) throw httpError('room not found', 404);
  const { key, room } = loaded;
  const memberId = String(body.memberId || '');
  const actor = await authorize(room, request, memberId);
  if (room.hostId !== memberId || !actor.host) throw httpError('not host', 403);

  const targetId = String(body.targetId || '');
  const target = room.members.find((member) => member.id === targetId);
  if (!target || target.id === room.hostId) throw httpError('invalid target');

  if (body.action === 'kick') {
    room.kicks[target.id] = true;
    room.members = room.members.filter((member) => member.id !== target.id);
    delete room.memberTokens[target.id];
  } else if (body.action === 'mute') {
    target.muted = true;
  } else if (body.action === 'unmute') {
    target.muted = false;
  } else if (body.action === 'transfer') {
    room.members.forEach((member) => { member.host = false; });
    target.host = true;
    room.hostId = target.id;
  } else {
    throw httpError('unsupported action');
  }

  await save(env, key, room);
  await broadcast(env, room.code, {
    type: 'members', members: publicRoom(room).members,
    kickedMemberId: body.action === 'kick' ? targetId : null,
  });
  return { ok: true };
}


async function leaveRoom(env, body, request) {
  const loaded = await load(env, body.code);
  if (!loaded) return { ok: true };
  const { key, room } = loaded;
  const memberId = String(body.memberId || '');
  const member = await authorize(room, request, memberId);
  if (room.hostId === memberId) {
    // Transfer host to the first remaining member; close room when empty.
    room.members = room.members.filter((m) => m.id !== memberId);
    delete room.memberTokens[memberId];
    if (room.members.length) {
      room.hostId = room.members[0].id;
      room.members[0].host = true;
    } else {
      await env.ROOMS.delete(key);
      await broadcast(env, room.code, { type: 'closed' });
      return { ok: true, closed: true };
    }
  } else {
    room.members = room.members.filter((m) => m.id !== memberId);
    delete room.memberTokens[memberId];
  }
  await save(env, key, room);
  await broadcast(env, room.code, { type: 'members', members: publicRoom(room).members });
  return { ok: true };
}
