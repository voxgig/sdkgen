// The `tls` client option through an HTTP CONNECT proxy, live: each probe
// loads one cat per numbered case (TLSPROXY_BASE_<i>, TLSPROXY_PIN_<i>,
// TLSPROXY_CA_<i>, TLSPROXY_VIA_<i>), routed through the proxy feature where
// TLSPROXY_VIA_<i> names a proxy, and prints what tlsOutcomes reads.

type TlsProxyCase = { host: '127.0.0.1' | '127.0.0.2', via: 'http' | 'https' | null, trust: 'pin' | 'ca', ok: boolean }

// The certificate is for 127.0.0.1 alone: a request naming 127.0.0.2 is
// refused through the proxy as it is directly, under a pin and under a ca.
// An https proxy, with a certificate of its own, is met with the normal
// trust, which the lane points at that certificate, and not with the pin.
const TLS_PROXY_CASES: TlsProxyCase[] = [
  { host: '127.0.0.2', via: 'http', trust: 'pin', ok: false },
  { host: '127.0.0.1', via: 'http', trust: 'pin', ok: true },
  { host: '127.0.0.2', via: null, trust: 'pin', ok: false },
  { host: '127.0.0.2', via: 'http', trust: 'ca', ok: false },
  { host: '127.0.0.1', via: 'http', trust: 'ca', ok: true },
  { host: '127.0.0.1', via: 'https', trust: 'pin', ok: true },
  { host: '127.0.0.2', via: 'https', trust: 'pin', ok: false },
]

// One certificate served on 127.0.0.1 and on 127.0.0.2, and a CONNECT proxy,
// plain and over TLS, that tunnels to the host and port it is asked for. Each
// log line is a request a server read, or a CONNECT a proxy was sent.
const TLS_PROXY_SERVER = `
const https = require('node:https')
const net = require('node:net')
const tls = require('node:tls')
const fs = require('node:fs')
const [cert, key, pcert, pkey, log] = process.argv.slice(2)
fs.writeFileSync(log, '')
const note = (line) => fs.appendFileSync(log, line + '\\n')
const serve = (host) => new Promise((resolve, reject) => {
  const server = https.createServer({ cert: fs.readFileSync(cert), key: fs.readFileSync(key) },
    (req, res) => {
      note(host + ' ' + req.method + ' ' + req.url)
      res.setHeader('content-type', 'application/json')
      res.end('{"over":"tls"}')
    })
  server.on('tlsClientError', () => {})
  server.on('error', reject)
  server.listen(0, host, () => resolve(server.address().port))
})
const tunnel = (scheme) => (client) => {
  let head = Buffer.alloc(0)
  const onData = (chunk) => {
    head = Buffer.concat([head, chunk])
    const end = head.indexOf('\\r\\n\\r\\n')
    if (end < 0) return
    client.removeListener('data', onData)
    const line = head.subarray(0, head.indexOf('\\r\\n')).toString()
    note(scheme + ' ' + line)
    const m = /^CONNECT (\\S+):(\\d+) /.exec(line)
    if (null == m) return client.end('HTTP/1.1 405 Method Not Allowed\\r\\n\\r\\n')
    const upstream = net.connect(Number(m[2]), m[1], () => {
      client.write('HTTP/1.1 200 Connection Established\\r\\n\\r\\n')
      upstream.write(head.subarray(end + 4))
      client.pipe(upstream)
      upstream.pipe(client)
    })
    upstream.on('error', () => client.destroy())
    client.on('error', () => upstream.destroy())
  }
  client.on('data', onData)
}
const proxy = net.createServer(tunnel('http'))
const secure = tls.createServer({ cert: fs.readFileSync(pcert), key: fs.readFileSync(pkey) }, tunnel('https'))
secure.on('tlsClientError', (e) => note('https refused ' + e.code))
const listen = (server) => new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve(server.address().port)))
Promise.all([serve('127.0.0.1'), serve('127.0.0.2')]).then(async ([one, two]) => {
  const ports = [one, two, await listen(proxy), await listen(secure)]
  console.log('listening ' + ports.join(' '))
}, () => console.log('no 127.0.0.2'))
`


const GO_PROBE = String.raw`package sdktest

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"testing"

	sdk "GOMODULE"
)

func TestTlsproxyProbe(t *testing.T) {
	n, _ := strconv.Atoi(os.Getenv("TLSPROXY_CASES"))
	for i := 1; i <= n; i++ {
		at := strconv.Itoa(i)
		options := map[string]any{
			"base": os.Getenv("TLSPROXY_BASE_" + at),
			"tls":  map[string]any{"fingerprint": os.Getenv("TLSPROXY_PIN_" + at), "ca": os.Getenv("TLSPROXY_CA_" + at)},
		}
		if via := os.Getenv("TLSPROXY_VIA_" + at); "" != via {
			options["feature"] = map[string]any{"proxy": map[string]any{"active": true, "url": via}}
		}
		client, err := sdk.NewDemoSDK(options)
		if nil == err {
			_, err = client.Cat(nil).Load(map[string]any{"id": "t" + at}, nil)
		}
		if nil == err {
			fmt.Println("tls-probe: " + at + " ok")
		} else {
			fmt.Println("tls-probe: " + at + " failed " + strings.SplitN(err.Error(), "\n", 2)[0])
		}
	}
	fmt.Println("tls-probe: ran " + strconv.Itoa(n))
}
`


const TLS_PROXY_PROBES: Record<string, string> = {
  go: GO_PROBE,
}


export { TLS_PROXY_CASES, TLS_PROXY_PROBES, TLS_PROXY_SERVER }
