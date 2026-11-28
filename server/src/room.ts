import { DurableObject } from "cloudflare:workers";
import { z } from "zod";
import { iceServers } from "./turn";

export const ROOM_TTL_MS = 24 * 60 * 60 * 1000;
export const MAX_MESSAGE_BYTES = 64 * 1024;
/** Clients ping every 10 s; three missed pings free the slot for a reconnect. */
export const STALE_AFTER_MS = 30_000;

const CREATED_AT_KEY = "created_at";

// Exact frames for the runtime's auto-response, which answers without waking
// a hibernated object. Other spellings of ping are answered in webSocketMessage.
export const PING_FRAME = '{"type":"ping"}';
export const PONG_FRAME = '{"type":"pong"}';

type Role = "host" | "guest";

interface Attachment {
	role: Role;
	/** Accept time, then the time of the last ping the object answered itself. */
	pingedAt: number;
	/** peer_left has been sent to the other peer for this socket. */
	left?: true;
	/** The server sent the close frame, so the client's reply needs no answer. */
	closing?: true;
}

const ClientMessage = z.discriminatedUnion("type", [
	z.object({ type: z.literal("signal"), data: z.record(z.string(), z.unknown()) }),
	z.object({ type: z.literal("bye") }),
	z.object({ type: z.literal("ping") }),
]);
type ClientMessage = z.infer<typeof ClientMessage>;

/**
 * Why the other peer is gone: `bye` is a real departure; `disconnected` means
 * only its signaling socket was lost, and its call may still be up.
 */
type LeaveReason = "bye" | "disconnected";

type ServerMessage =
	| { type: "welcome"; role: Role; peer_present: boolean; ice_servers: unknown[] }
	| { type: "peer_joined" }
	| { type: "peer_left"; reason: LeaveReason }
	| { type: "signal"; data: Record<string, unknown> }
	| { type: "error"; reason: string }
	| { type: "pong" };

/**
 * One call room per code. At most two peers (host, guest); everything a peer
 * sends is either relayed to the other peer or answered here.
 */
export class Room extends DurableObject<Env> {
	constructor(ctx: DurableObjectState, env: Env) {
		super(ctx, env);
		ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair(PING_FRAME, PONG_FRAME));
	}

	/** Claims this code for a new room. False when the code is already in use. */
	async create(): Promise<boolean> {
		if ((await this.ctx.storage.get<number>(CREATED_AT_KEY)) !== undefined) return false;
		const now = Date.now();
		await this.ctx.storage.put(CREATED_AT_KEY, now);
		await this.ctx.storage.setAlarm(now + ROOM_TTL_MS);
		return true;
	}

	async fetch(_request: Request): Promise<Response> {
		if (!(await this.accepting())) return new Response("unknown or expired code\n", { status: 404 });
		if (this.freeRole() === null && this.staleSockets().length === 0) {
			return new Response("room is full\n", { status: 409 });
		}

		const servers = await iceServers(this.env);
		// The alarm may have expired the room (and closed its sockets) while
		// the TURN request was in flight.
		if (!(await this.accepting())) return new Response("unknown or expired code\n", { status: 404 });

		// The TURN request let other connections in; one may have taken the
		// slot or pinged its way out of staleness, so decide only now. Stale
		// sockets go first even when a slot is free: a lone stale socket is
		// usually the reconnecting phone's own old connection, and pairing the
		// newcomer with it would leave both waiting on a peer that isn't there.
		for (const stale of this.staleSockets()) this.evict(stale);
		const role = this.freeRole();
		if (role === null) return new Response("room is full\n", { status: 409 });

		const pair = new WebSocketPair();
		const [client, server] = [pair[0], pair[1]];
		this.ctx.acceptWebSocket(server, [role]);
		server.serializeAttachment({ role, pingedAt: Date.now() } satisfies Attachment);

		const other = this.peerOf(server);
		send(server, { type: "welcome", role, peer_present: other !== undefined, ice_servers: servers });
		if (other) send(other, { type: "peer_joined" });

		console.log({ msg: "[teleport] peer connected", role, peers: this.openSockets().length });
		return new Response(null, { status: 101, webSocket: client });
	}

	private async accepting(): Promise<boolean> {
		const createdAt = await this.ctx.storage.get<number>(CREATED_AT_KEY);
		return createdAt !== undefined && Date.now() < createdAt + ROOM_TTL_MS;
	}

	async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
		const parsed = parseClientMessage(message);
		if ("reason" in parsed) {
			send(ws, { type: "error", reason: parsed.reason });
			return;
		}

		const msg = parsed.message;
		switch (msg.type) {
			case "signal": {
				const other = this.peerOf(ws);
				if (other) {
					send(other, { type: "signal", data: msg.data });
				} else {
					console.log({ msg: "[teleport] signal dropped: no peer", role: attachment(ws).role });
				}
				return;
			}
			case "bye":
				this.depart(ws, "bye");
				ws.serializeAttachment({ ...attachment(ws), closing: true } satisfies Attachment);
				ws.close(1000, "bye");
				return;
			case "ping":
				ws.serializeAttachment({ ...attachment(ws), pingedAt: Date.now() } satisfies Attachment);
				send(ws, { type: "pong" });
				return;
		}
	}

	async webSocketClose(ws: WebSocket, code: number): Promise<void> {
		this.depart(ws, "disconnected");
		// Hibernatable sockets still reach this handler in CLOSING and the runtime
		// does not answer the client's close frame (cloudflare/workerd#8426);
		// without this reply the client only sees 1006 after ~10 s.
		if (!attachment(ws).closing && ws.readyState !== WebSocket.CLOSED) {
			ws.close(sendableCloseCode(code), "closed");
		}
	}

	async webSocketError(ws: WebSocket, error: unknown): Promise<void> {
		console.error({ msg: "[teleport] socket error", role: attachment(ws).role, error: String(error) });
		this.depart(ws, "disconnected");
	}

	async alarm(): Promise<void> {
		for (const ws of this.openSockets()) {
			ws.serializeAttachment({ ...attachment(ws), left: true, closing: true } satisfies Attachment);
			ws.close(1000, "room expired");
		}
		await this.ctx.storage.deleteAll();
		console.log({ msg: "[teleport] room expired" });
	}

	/** Tells the other peer that `ws` is gone, once per socket. */
	private depart(ws: WebSocket, reason: LeaveReason): void {
		const att = attachment(ws);
		if (att.left) return;
		ws.serializeAttachment({ ...att, left: true } satisfies Attachment);
		const other = this.peerOf(ws);
		if (other) send(other, { type: "peer_left", reason });
		console.log({ msg: "[teleport] peer left", role: att.role, reason });
	}

	/**
	 * Frees a slot held by a socket that stopped pinging (a phone that lost its
	 * network without closing) so the same phone can reconnect instead of
	 * getting 409 until TCP gives up.
	 */
	private evict(ws: WebSocket): void {
		const att = attachment(ws);
		ws.serializeAttachment({ ...att, closing: true } satisfies Attachment);
		this.depart(ws, "disconnected");
		ws.close(4000, "stale");
		console.log({ msg: "[teleport] evicted stale peer", role: att.role });
	}

	/** Open sockets whose last ping (or accept, if none) is older than STALE_AFTER_MS. */
	private staleSockets(): WebSocket[] {
		const now = Date.now();
		return this.openSockets().filter((ws) => {
			// Exact ping frames are answered by the runtime and only show up here.
			const autoPingAt = this.ctx.getWebSocketAutoResponseTimestamp(ws)?.getTime() ?? 0;
			return now - Math.max(attachment(ws).pingedAt, autoPingAt) > STALE_AFTER_MS;
		});
	}

	private openSockets(): WebSocket[] {
		return this.ctx.getWebSockets().filter((ws) => ws.readyState === WebSocket.OPEN && !attachment(ws).left);
	}

	private peerOf(ws: WebSocket): WebSocket | undefined {
		return this.openSockets().find((other) => other !== ws);
	}

	private freeRole(): Role | null {
		const taken = new Set(this.openSockets().map((ws) => attachment(ws).role));
		if (!taken.has("host")) return "host";
		if (!taken.has("guest")) return "guest";
		return null;
	}
}

function attachment(ws: WebSocket): Attachment {
	// Every socket gets its attachment right after acceptWebSocket.
	return ws.deserializeAttachment() as Attachment;
}

function send(ws: WebSocket, message: ServerMessage): void {
	ws.send(JSON.stringify(message));
}

// close() accepts 1000 and the application range only; 1001, 1005, 1006 etc.
// are reported by the client but can't be echoed.
function sendableCloseCode(code: number): number {
	return code >= 3000 && code <= 4999 ? code : 1000;
}

function parseClientMessage(message: string | ArrayBuffer): { message: ClientMessage } | { reason: string } {
	if (typeof message !== "string") return { reason: "binary frames are not supported" };
	if (byteLengthExceeds(message, MAX_MESSAGE_BYTES)) return { reason: `message larger than ${MAX_MESSAGE_BYTES} bytes` };

	let json: unknown;
	try {
		json = JSON.parse(message);
	} catch (error) {
		if (error instanceof SyntaxError) return { reason: "invalid JSON" };
		throw error;
	}

	const result = ClientMessage.safeParse(json);
	if (!result.success) {
		const problems = result.error.issues.map((issue) =>
			issue.path.length > 0 ? `${issue.path.join(".")}: ${issue.message}` : issue.message,
		);
		return { reason: `malformed message: ${problems.join("; ")}` };
	}
	return { message: result.data };
}

function byteLengthExceeds(text: string, limit: number): boolean {
	// UTF-8 needs at most 3 bytes per UTF-16 code unit, so short strings skip the encode.
	if (text.length > limit) return true;
	if (text.length * 3 <= limit) return false;
	return new TextEncoder().encode(text).byteLength > limit;
}
