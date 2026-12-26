// Asks a T3 Code server to update itself, as the T3 Code app does: the
// server.updateServerWithProgress request over the server's websocket. Run with
// Node.js 22 or newer (built-in WebSocket) on the server's network:
//   node self-update-client.mjs <target version> < token
// The bearer token (scope environment:maintain) is read from stdin, so it is
// never on a command line. Prints the message tags it receives and exits when
// the request ends or the server closes the connection (it stops during the
// update); the caller checks the result in service-state.json.
import { readFileSync } from "node:fs";

const target = process.argv[2];
const token = readFileSync(0, "utf8").trim();
if (!target || !token) {
    console.error("usage: node self-update-client.mjs <target version> < token");
    process.exit(2);
}

const started = Date.now();
const log = (...args) => console.log(`${((Date.now() - started) / 1000).toFixed(1)}s`, ...args);
const ws = new WebSocket("ws://127.0.0.1:3773/ws?orchestrationProtocol=2", {
    headers: { Authorization: `Bearer ${token}` },
});
ws.onopen = () => {
    log("connected; requesting the update to", target);
    ws.send(JSON.stringify({
        _tag: "Request",
        id: "1",
        tag: "server.updateServerWithProgress",
        payload: { targetVersion: target },
        headers: [],
    }));
};
ws.onmessage = (event) => {
    let message;
    try {
        message = JSON.parse(String(event.data));
    } catch {
        return;
    }
    if (message._tag === "Ping") {
        ws.send(JSON.stringify({ _tag: "Pong" }));
        return;
    }
    log(String(event.data).slice(0, 400));
    if (message._tag === "Exit" && message.requestId === "1") {
        const failed = message.exit?._tag === "Failure";
        ws.close();
        process.exit(failed ? 1 : 0);
    }
};
ws.onclose = (event) => {
    log("connection closed", event.code);
    process.exit(0);
};
ws.onerror = () => log("websocket error");
setTimeout(() => {
    log("no answer within 10 minutes");
    process.exit(1);
}, 600_000);
