// The c transport's TLS, live: a probe that fetches one URL through the SDK's
// own client, and a server that answers it over TLS.


// One line per request it reads, so a handshake the client refused leaves
// none at all. `to` maps a path to the URL it is redirected to.
const TLS_SERVER = `
const https = require('node:https')
const fs = require('node:fs')
const [cert, key, log, to] = process.argv.slice(2)
const away = JSON.parse(to || '{}')
fs.writeFileSync(log, '')
const server = https.createServer({ cert: fs.readFileSync(cert), key: fs.readFileSync(key) },
  (req, res) => {
    fs.appendFileSync(log, req.method + ' ' + req.url + '\\n')
    if (null != away[req.url]) {
      res.writeHead(302, { location: away[req.url] })
      return res.end()
    }
    res.setHeader('content-type', 'application/json')
    res.end('{"over":"tls"}')
  })
server.on('tlsClientError', () => {})
server.listen(0, '127.0.0.1', () => console.log('listening ' + server.address().port))
`


const TLS_PROBE = String.raw`
#include "api.h"

#include <stdio.h>

int main(int argc, char** argv) {
  if (argc < 2) return 2;
  DemoSDK* sdk = demo_sdk_new(NULL, NULL);
  PNError* err = NULL;
  voxgig_value* res = http_fetch(sdk_get_root_ctx(sdk), argv[1],
    cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
  if (err) printf("tls-probe: %s: %s\n", err->code, err->msg);
  else printf("tls-probe: %lld %s\n", (long long)to_int(getp(res, "status")), get_str(res, "body"));
  return 0;
}
`


// A server that answers over TLS and then closes the connection without
// close_notify, as some servers do: the body has no length, so the close is
// what ends it.
const TLS_EOF_SERVER = String.raw`
const tls = require('node:tls')
const fs = require('node:fs')
const [cert, key] = process.argv.slice(2)
const server = tls.createServer({ cert: fs.readFileSync(cert), key: fs.readFileSync(key) }, (socket) => {
  let seen = ''
  socket.on('error', () => {})
  socket.on('data', (chunk) => {
    seen += chunk
    if (!seen.includes('\r\n\r\n')) return
    socket.write('HTTP/1.1 200 OK\r\ncontent-type: application/json\r\nconnection: close\r\n\r\n' +
      '{"over":"tls"}', () => socket.destroy())
  })
})
server.on('tlsClientError', () => {})
server.listen(0, '127.0.0.1', () => console.log('listening ' + server.address().port))
`


// The lua SDK's direct() against TLS_BASE: the data it read, or its error.
const TLS_EOF_LUA_PROBE = String.raw`
local sdk = require("demo_sdk")
local client = sdk.new({ base = os.getenv("TLS_BASE") })
local res = client:direct({ path = "p" })
if res.ok then
  print("tls-eof: ok " .. tostring(type(res.data) == "table" and res.data.over or res.data))
else
  local err = res.err
  print("tls-eof: failed " .. tostring(type(err) == "table" and (err.msg or err.message) or err))
end
`


// Files over TLS: one sent in two halves, one never finished, and a path that is never answered.
const TLS_FILE_SERVER = String.raw`
const https = require('node:https')
const fs = require('node:fs')
const [cert, key] = process.argv.slice(2)
const file = Buffer.alloc(100000, 'f')
const server = https.createServer({ cert: fs.readFileSync(cert), key: fs.readFileSync(key) }, (req, res) => {
  req.resume()
  if (req.url.startsWith('/mute/')) return
  if ('GET' !== req.method) {
    res.writeHead(200, { 'content-type': 'application/json' })
    return req.on('end', () => setTimeout(() => res.end('{}'), 1000))
  }
  res.writeHead(200, { 'content-type': 'image/png', 'content-length': file.length })
  res.write(file.subarray(0, 50000))
  if (req.url.startsWith('/slow/')) setTimeout(() => res.end(file.subarray(50000)), 500)
})
server.listen(0, '127.0.0.1', () => console.log('listening ' + server.address().port))
`


// Five file transfers by the lua SDK against TLS_BASE, a line for each.
const TLS_FILE_LUA_PROBE = String.raw`
local sdk = require("demo_sdk")
local function file(path, connect, idle)
  local client = sdk.new({ base = os.getenv("TLS_BASE") .. path,
    feature = { binary = { active = true, connect = connect, idle = idle } } })
  local ent = client:Artwork()
  ent:data_set({ id = "a1" })
  ent:match_set({ id = "a1" })
  return ent:binary()
end
local function say(name, out, err)
  local limit = type(err) == "table" and err.timeout or {}
  print("tls-file: " .. name .. " " .. (err == nil and "ok " .. (type(out) == "string" and #out or "") or
    table.concat({ tostring(err.code), tostring(limit.kind), tostring(limit.ms) }, " ")))
end
local bytes = string.rep("x", 200000)
say("paused", file("/slow", 5000, 5000):bytes())
say("stalled", file("/stall", 5000, 400):bytes())
say("unanswered", file("/mute", 400, 5000):bytes())
say("written", file("", 900, 5000):put(bytes))
say("unheard", file("/mute", 5000, 400):put(bytes))
`


export {
  TLS_EOF_LUA_PROBE,
  TLS_EOF_SERVER,
  TLS_FILE_LUA_PROBE,
  TLS_FILE_SERVER,
  TLS_PROBE,
  TLS_SERVER,
}
