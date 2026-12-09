import { connectBridge } from "./mcp-bridge-client.js";

const APP = "synth-demo";
const NAMED = ["black", "white", "red", "green", "blue", "yellow", "orange", "purple", "pink", "gray", "grey", "cyan", "magenta", "brown", "lime", "navy", "teal", "silver", "maroon", "olive", "aqua", "fuchsia"];

const $ = (id) => document.getElementById(id);

function sameOriginPage() {
  const path = location.pathname.replace(/\/index\.html$/, "");
  return path === "/demo" || path === "/demo/";
}

function initialBridgeURL() {
  const fromQuery = new URLSearchParams(location.search).get("bridge");
  if (fromQuery) return fromQuery;
  if ((location.protocol === "https:" || location.protocol === "http:") && location.host && sameOriginPage()) {
    const ws = location.protocol === "https:" ? "wss:" : "ws:";
    return `${ws}//${location.host}/page`;
  }
  return "";
}

$("bridge-url").value = initialBridgeURL();

function bridgeURL() {
  return $("bridge-url").value.trim();
}

const stateEl = $("state");
const sessionEl = $("session");
const approvalEl = $("approval");
const shown = $("shown");
const logEl = $("log");
let calls = 0;
const activity = [];
let countdownTimer = 0;

function colorOK(value) {
  if (typeof value !== "string") return false;
  if (/^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/.test(value)) return true;
  return NAMED.includes(value.toLowerCase());
}

function log(tool, outcome) {
  calls += 1;
  activity.unshift({ tool, outcome, at: new Date() });
  activity.splice(20);
  logEl.replaceChildren();
  for (const item of activity) {
    const li = document.createElement("li");
    li.textContent = `${item.at.toLocaleTimeString()} ${item.tool} — ${item.outcome}`;
    logEl.append(li);
  }
}

const tools = [
  {
    name: "set_background_color",
    title: "Set background color",
    description: "Set the page background color. Accepts #rgb, #rrggbb, or a small set of CSS color names.",
    inputSchema: {
      type: "object",
      properties: { color: { type: "string", minLength: 1, maxLength: 32 } },
      required: ["color"],
      additionalProperties: false,
    },
    execute(args) {
      if (!colorOK(args.color)) {
        log("set_background_color", "rejected");
        return { content: [{ type: "text", text: "Color must be #rgb, #rrggbb, or a known CSS color name." }], isError: true };
      }
      document.body.style.background = args.color;
      log("set_background_color", "allowed");
      return `Background set to ${args.color}.`;
    },
  },
  {
    name: "show_text",
    description: "Display a short message on the page.",
    inputSchema: {
      type: "object",
      properties: { text: { type: "string", maxLength: 500 } },
      required: ["text"],
      additionalProperties: false,
    },
    execute(args) {
      shown.textContent = String(args.text ?? "");
      log("show_text", "allowed");
      return `Showing ${String(args.text).length} characters.`;
    },
  },
  {
    name: "read_state",
    description: "Read the current background, shown text, and how many tool calls this page has handled.",
    inputSchema: { type: "object", additionalProperties: false },
    annotations: { readOnlyHint: true },
    execute() {
      log("read_state", "allowed");
      return JSON.stringify({
        background: document.body.style.background || "",
        text: shown.textContent,
        calls,
      });
    },
  },
];

let handle = null;

function showSession() {
  if (!handle) return;
  sessionEl.classList.remove("hidden");
  $("agent-url").value = handle.agentUrl || "";
  $("agent-token").value = handle.agentToken || "";
  $("prompt").value = handle.getAgentPrompt();
}

function setState(state) {
  stateEl.textContent = state;
  stateEl.className = `badge ${state}`;
  $("connect").disabled = state === "connecting" || state === "registered" || state === "approved" || state === "pending_agent";
  if (state === "registered" || state === "approved" || state === "pending_agent") showSession();
  if (state === "revoked" || state === "expired") {
    approvalEl.classList.add("hidden");
  }
}

async function connect() {
  const url = bridgeURL();
  if (!url) {
    log("connect", "enter a bridge URL, for example wss://bridge.example.com/page");
    return;
  }
  handle = await connectBridge({
    url,
    app: APP,
    tools,
    onStateChange: setState,
    onAgentRequest(request) {
      approvalEl.classList.remove("hidden");
      $("approval-summary").textContent =
        `An agent wants to control this page — client: ${request.agent.clientName || "unknown"}, network: ${request.agent.ipPrefix}`;
      const tick = () => {
        const left = Math.max(0, Math.ceil((request.expiresAt.getTime() - Date.now()) / 1000));
        $("countdown").textContent = `${left}s`;
      };
      tick();
      clearInterval(countdownTimer);
      countdownTimer = setInterval(tick, 500);
      $("allow").onclick = () => {
        request.approve();
        approvalEl.classList.add("hidden");
        clearInterval(countdownTimer);
      };
      $("deny").onclick = () => {
        request.deny();
        approvalEl.classList.add("hidden");
        clearInterval(countdownTimer);
      };
    },
    onAgentStatus() {
      showSession();
    },
    onError(err) {
      log("bridge", err.code || err.message);
    },
    onHosted(msg) {
      const code = msg.code ? String(msg.code) : String(msg.state || msg.type || "");
      log("hosted", code);
      if (msg.type === "hosted.accepted" || msg.type === "hosted.status") {
        noteChat("status", code + (msg.queue_position ? " queue " + msg.queue_position : ""));
      }
      if (msg.type === "hosted.error") noteChat("error", String(msg.message || code));
    },
    onChatAgent(msg) {
      noteChat("agent", msg.text);
    },
  });
  showSession();
  const invite = inviteFromHash();
  if (invite) handle.requestHosted(invite);
}

function inviteFromHash() {
  const hash = new URLSearchParams(location.hash.replace(/^#/, ""));
  return hash.get("invite") || "";
}

function noteChat(who, text) {
  const li = document.createElement("li");
  li.textContent = who + ": " + text;
  $("chat").append(li);
}

async function copy(text) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    const area = document.createElement("textarea");
    area.value = text;
    document.body.append(area);
    area.select();
    document.execCommand("copy");
    area.remove();
  }
}

$("connect").onclick = () => {
  connect().catch((err) => log("connect", err.message || "failed"));
};
$("copy-url").onclick = () => copy($("agent-url").value);
$("copy-token").onclick = () => copy($("agent-token").value);
$("copy-prompt").onclick = () => copy($("prompt").value);
$("rotate").onclick = async () => {
  if (!handle) return;
  await handle.rotate();
  showSession();
  log("rotate", "new key");
};
$("chat-send").onclick = () => {
  if (!handle) return;
  const text = $("chat-text").value;
  if (!text) return;
  noteChat("you", text);
  handle.sendChat(text);
  $("chat-text").value = "";
};
$("revoke").onclick = async () => {
  if (!handle) return;
  await handle.revoke();
  handle = null;
  sessionEl.classList.add("hidden");
  log("revoke", "session ended");
};

const storageKey = bridgeURL() ? `mcp-bridge:${bridgeURL()}:${APP}` : "";
if (storageKey && sessionStorage.getItem(storageKey)) {
  connect().catch((err) => log("resume", err.message || "failed"));
}
