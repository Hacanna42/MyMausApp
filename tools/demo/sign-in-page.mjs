#!/usr/bin/env node
// Shows the demo's made-up sign-in page (sign-in.html) in the agent browser of a `qa-server.sh start --demo` computer,
// so Scout's sign-in card has a live page to preview. Open the agent's browser from the card first; the page is served
// from this file and nothing goes out to the network.
//
//   node tools/demo/sign-in-page.mjs <datadir>

import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';

const [datadir] = process.argv.slice(2);
if (!datadir) {
  console.error('usage: node tools/demo/sign-in-page.mjs <datadir>');
  process.exit(2);
}
const site = 'https://neibor.ludinf.app';
const page = readFileSync(new URL('./sign-in.html', import.meta.url)).toString('base64');

// The running browser writes its debugging port into its profile.
const profiles = join(datadir, 'agent-browser-profiles');
const ports = readdirSync(profiles)
  .map((name) => join(profiles, name, 'DevToolsActivePort'))
  .filter((file) => statSync(file, { throwIfNoEntry: false })?.isFile())
  .sort((a, b) => statSync(b).mtimeMs - statSync(a).mtimeMs);
if (!ports.length) throw new Error("the agent's browser is not running: open it from the sign-in card first");
const [port] = readFileSync(ports[0], 'utf8').split('\n');
const tab = (await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()).find((t) => t.type === 'page');
if (!tab) throw new Error('the agent browser has no open page');

const socket = new WebSocket(tab.webSocketDebuggerUrl);
await new Promise((resolve, reject) => {
  socket.onopen = resolve;
  socket.onerror = reject;
});
let lastId = 0;
const replies = new Map();
const listeners = [];
socket.onmessage = ({ data }) => {
  const message = JSON.parse(data);
  if (replies.has(message.id)) {
    replies.get(message.id)(message);
    replies.delete(message.id);
  } else {
    for (const listener of listeners) listener(message);
  }
};
const send = (method, params = {}) =>
  new Promise((resolve) => {
    const id = ++lastId;
    replies.set(id, resolve);
    socket.send(JSON.stringify({ id, method, params }));
  });

listeners.push(({ method, params }) => {
  if (method !== 'Fetch.requestPaused') return;
  const isPage = new URL(params.request.url).pathname.startsWith('/sign-in');
  send('Fetch.fulfillRequest', {
    requestId: params.requestId,
    responseCode: isPage ? 200 : 404,
    responseHeaders: [{ name: 'content-type', value: 'text/html; charset=utf-8' }],
    body: isPage ? page : '',
  });
});
const loaded = new Promise((resolve) => listeners.push(({ method }) => method === 'Page.loadEventFired' && resolve()));
await send('Fetch.enable', { patterns: [{ urlPattern: `${site}/*` }] });
await send('Page.enable');
await send('Page.navigate', { url: `${site}/sign-in?next=/day-pass` });
await loaded;
await send('Fetch.disable');
socket.close();
console.log(`opened ${site}/sign-in in the agent browser`);
