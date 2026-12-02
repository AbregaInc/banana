import assert from "node:assert/strict";
import { test } from "node:test";
import { desktopRelay, DesktopRelayRoom, maxRelayChunks } from "../src/desktop-relay.js";
import { setup, device } from "./helpers.js";

class Socket {
  constructor(role, nonce) { this.attachment = { role, nonce, expiresAt: Date.now() + 60_000 }; this.sent = []; this.closed = []; }
  deserializeAttachment() { return this.attachment; }
  serializeAttachment(value) { this.attachment = value; }
  send(value) { this.sent.push(value); }
  close(...result) { this.closed.push(result); }
}

const nonce = "f".repeat(32);
const id = "a".repeat(32);
const frame = (id) => new TextEncoder().encode(id + "opaque sealed data, unreadable by relay").buffer;
const partialFrame = (id, tag = "chunk") => new TextEncoder().encode("+" + id + `opaque ${tag} data, unreadable by relay`).buffer;

test("one client request is sent only to the host and the reply only to that client", () => {
  const host = new Socket("host", nonce), client = new Socket("client", nonce), other = new Socket("client", nonce);
  const room = new DesktopRelayRoom({ getWebSockets: (role) => role === "host" ? [host] : [client, other] });
  const request = frame(id);
  room.webSocketMessage(client, request);
  assert.deepEqual(host.sent, [request]);
  room.webSocketMessage(other, request);
  assert.equal(other.closed[0][0], 1008);
  assert.deepEqual(host.sent, [request]);
  room.webSocketMessage(host, frame("b".repeat(32)));
  assert.deepEqual(client.sent, []);
  const response = frame(id);
  room.webSocketMessage(host, response);
  assert.deepEqual(client.sent, [response]);
  assert.deepEqual(other.sent, []);
  assert.equal(client.closed[0][0], 1000);
  room.webSocketClose(client);
  assert.deepEqual(host.sent, [request]);
});

test("a stale attachment is rejected and an interrupted request cancels its host job", () => {
  const host = new Socket("host", nonce), client = new Socket("client", nonce), old = new Socket("client", "e".repeat(32));
  const room = new DesktopRelayRoom({ getWebSockets: (role) => role === "host" ? [host] : [client, old] });
  const request = frame(id);
  room.webSocketMessage(old, request);
  assert.equal(old.closed[0][0], 1008);
  room.webSocketMessage(client, request);
  room.webSocketClose(client);
  assert.deepEqual(host.sent, [request, "cancel:" + id]);
  room.webSocketClose(host);
  assert.equal(client.closed[1][0], 1011);
  assert.equal(old.closed.length, 1);
});

test("relay rooms are account scoped and receive no bearer credentials", async () => {
  const seen = [];
  const relay = desktopRelay({
    idFromName: (name) => name,
    get: (scope) => ({ fetch: (request) => {
      seen.push({ scope, auth: request.headers.get("authorization") });
      return new Response(null, { status: 204 });
    } }),
  });
  const url = "https://plan.example/v1/desktop/Banana-" + "a".repeat(24) + "/client";
  const request = new Request(url, { headers: { upgrade: "websocket", authorization: "Bearer opaque-token" } });
  await relay("one", "link", "client", undefined, request);
  await relay("two", "link", "client", undefined, request);
  assert.notEqual(seen[0].scope, seen[1].scope);
  assert.ok(seen.every((record) => record.auth === null));
});

test("the service rejects an unauthenticated upgrade before reaching the relay room", async () => {
  const s = setup();
  const route = "/v1/desktop/Banana-" + "a".repeat(24) + "/client";
  assert.equal((await s.call("GET", route, { headers: { upgrade: "websocket" } })).status, 401);
  s.google.person("code", "subject", "noor@plan.example");
  const { session } = (await s.signIn("code", device("phone-0001"))).json;
  assert.equal((await s.call("GET", route, { session, headers: { upgrade: "websocket" } })).status, 404);
});

test("host streams + chunks before final delivery, rejects partial client frames, and cancels on mid-stream disconnect", () => {
  const host = new Socket("host", nonce);
  const client = new Socket("client", nonce);
  const room = new DesktopRelayRoom({ getWebSockets: (role) => role === "host" ? [host] : [client] });

  // Client cannot send a '+' partial frame.
  room.webSocketMessage(client, partialFrame(id));
  assert.equal(client.closed[0][0], 1008);

  const client2 = new Socket("client", nonce);
  const room2 = new DesktopRelayRoom({ getWebSockets: (role) => role === "host" ? [host] : [client2] });
  const req = frame(id);
  const c1 = partialFrame(id, "1");
  const c2 = partialFrame(id, "2");
  const done = frame(id);
  room2.webSocketMessage(client2, req);
  room2.webSocketMessage(host, c1);
  room2.webSocketMessage(host, c2);
  assert.deepEqual(client2.sent, [c1, c2]);
  assert.equal(client2.closed.length, 0);
  room2.webSocketMessage(host, done);
  assert.deepEqual(client2.sent, [c1, c2, done]);
  assert.equal(client2.closed[0][0], 1000);

  // Mid-stream disconnect cancels host work and chunk cap rejects flood.
  const host3 = new Socket("host", nonce);
  const client3 = new Socket("client", nonce);
  const room3 = new DesktopRelayRoom({ getWebSockets: (role) => role === "host" ? [host3] : [client3] });
  const id3 = "c".repeat(32);
  room3.webSocketMessage(client3, frame(id3));
  room3.webSocketMessage(host3, partialFrame(id3));
  room3.webSocketClose(client3);
  assert.deepEqual(host3.sent.slice(-1), ["cancel:" + id3]);

  const host4 = new Socket("host", nonce);
  const client4 = new Socket("client", nonce);
  client4.attachment.chunks = maxRelayChunks;
  const id4 = "d".repeat(32);
  client4.attachment.id = id4;
  const room4 = new DesktopRelayRoom({ getWebSockets: (role) => role === "host" ? [host4] : [client4] });
  room4.webSocketMessage(host4, partialFrame(id4));
  assert.equal(client4.closed[0][0], 1008);
});
