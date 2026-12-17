import test from 'node:test'
import assert from 'node:assert/strict'
import { analyze, summary, cleanURL } from '../src/analysis.js'
import { packets, csvPackets } from '../src/packets.js'

const b64 = (b) => b.toString('base64')
const hex = (s) => Buffer.from(s.replace(/ /g, ''), 'hex')
const ipv4 = hex('45000024 00000000 40110000 c0000201 c6336402 12340035 00100000')
const data = Buffer.concat([hex('000102030405 060708090a0b 8100 0001 0800'), ipv4, Buffer.from('secret!!')])
function pcap(payload, link = 1, big = false) {
  const b = Buffer.alloc(40)
  const put = big ? 'writeUInt32BE' : 'writeUInt32LE'
  b[put](0xa1b2c3d4, 0)
  b[put](big ? 0x20004 : 0x40002, 4)
  b[put](65535, 16)
  b[put](link, 20)
  b[put](payload.length, 32)
  b[put](payload.length, 36)
  return Buffer.concat([b, payload])
}
function block(kind, bytes) {
  const len = 12 + 4 * Math.ceil(bytes.length / 4)
  const b = Buffer.alloc(len)
  b.writeUInt32LE(kind, 0)
  b.writeUInt32LE(len, 4)
  bytes.copy(b, 8)
  b.writeUInt32LE(len, len - 4)
  return b
}
function pcapng() {
  const packet = Buffer.alloc(20)
  packet.writeUInt32LE(data.length, 12)
  packet.writeUInt32LE(data.length, 16)
  const first = block(6, Buffer.concat([packet, data]))
  packet.writeUInt32LE(123456, 8)
  return Buffer.concat([
    block(0x0a0d0d0a, hex('4d3c2b1a 01000000 ffffffffffffffff')),
    block(1, hex('01000000 ffff0000')),
    first,
    block(6, Buffer.concat([packet, data])),
  ])
}
test('PCAP in either byte order and PCAPNG isolate VLAN IPv4 metadata', () => {
  for (const raw of [pcap(data), pcap(data, 1, true), pcapng()]) {
    const report = analyze({
      kind: 'files',
      files: [{ name: 'traffic.cap', role: 'packets', text: b64(raw) }],
    })
    assert.equal(report.files.length, 0)
    const p = report.packets[0]
    assert.equal(p.from, '192.0.2.1')
    assert.equal(p.to, '198.51.100.2')
    assert.equal(p.protocol, 'UDP')
    assert.equal(p.srcPort, 4660)
    assert.equal(p.dstPort, 53)
    assert.doesNotMatch(JSON.stringify(summary(report)), /secret|c2VjcmV0/)
  }
  assert.equal(packets(b64(pcapng()), 2).rows[1].start, 123)
  assert.equal(packets(b64(pcapng()), 1).limited, true)
})
test('IPv6 extension, fragments, short frames, unknown protocols and links', () => {
  const ip6 = hex(
    '60000000 00140040 20010db8000000000000000000000001 20010db8000000000000000000000002 0600000000000000 abcd01bb 00000000 00000000',
  )
  const parse = (data, link = 101) => packets(b64(pcap(data, link)), 5).rows[0]
  assert.equal(parse(ip6).dstPort, 443)
  assert.equal(parse(ip6).protocol, 'TCP')
  const fragment = Buffer.from(ipv4)
  fragment[7] = 4
  assert.equal(parse(fragment).dstPort, undefined)
  fragment[9] = 253
  assert.equal(parse(fragment).protocol, 'IP 253')
  assert.equal(parse(data, 999).protocol, 'LINKTYPE 999')
  assert.equal(parse(ipv4.subarray(0, 21)).truncated, true)
  for (const sample of [Buffer.alloc(10), pcap(data).subarray(0, 41), pcapng().subarray(0, -1)]) {
    assert.throws(() => packets(b64(sample), 10), /PCAP/)
  }
})
test('Wireshark CSV accepts arbitrary protocol labels and ignores Info', () => {
  const csv =
    '\ufeff"No.","Time","Source","Destination","Protocol","Length","Info"\r\n1,0.12,a,b,"My,Protocol",64,"secret, ""quoted""\nnext"\r\n2,1.1,b,a,QUIC,90,x'
  const local = csvPackets('Источник,Назначение,Протокол,Длина,Время\na,b,QUIC,90,1.1', 10)
  assert.equal(local.rows[0].protocol, 'QUIC')
  const result = csvPackets(csv, 10)
  assert.equal(result.rows.length, 2)
  assert.equal(result.rows[0].start, 120)
  assert.equal(result.rows[0].protocol, 'My,Protocol')
  assert.equal(result.rows[1].protocol, 'QUIC')
  assert.equal(csvPackets(csv, 1).limited, true)
  assert.doesNotMatch(JSON.stringify(result), /secret|quoted/)
  assert.equal(csvPackets('x,y,z\na,b,c', 10), null)
})
test('redacted API, delivery and timing retain no request bodies or tokens', () => {
  const r = analyze({
    kind: 'snapshot',
    url: 'http://lab.test/app?secret',
    html: '',
    resources: [
      {
        url: 'https://remote.test/file?secret',
        protocol: 'h3',
        worker: true,
        delivery: 'cache',
        dns: 5,
        wait: 83,
      },
    ],
    traffic: [
      {
        url: 'wss://u:secret@lab.test:9000/chat?secret#secret',
        source: 'WebSocket',
        state: 'open',
        script: 'http://lab.test/script.js?secret',
        incoming: 3,
        body: 'secret',
      },
    ],
  })
  assert.equal(r.entries[0].from, 'http://lab.test/app')
  assert.equal(r.entries[0].cross, true)
  assert.equal(r.entries[0].worker, true)
  assert.equal(r.entries[0].wait, 83)
  assert.equal(r.entries[0].protocol, 'h3')
  assert.equal(r.calls[0].url, 'wss://lab.test:9000/chat')
  assert.equal(r.calls[0].incoming, 3)
  assert.equal(cleanURL('mqtt://u:p@lab.test:1883/a?secret'), 'mqtt://lab.test:1883/a')
  assert.doesNotMatch(JSON.stringify(summary(r)), /secret/)
})
test('HAR keeps IP, transport and frame counts, without frame data', () => {
  const item = {
    request: { url: 'wss://app.test:8443/chat?hidden' },
    response: { httpVersion: 'HTTP/1.1', status: 101 },
    serverIPAddress: '2001:db8::1',
    _webSocketMessages: [
      { type: 'send', data: 'hidden' },
      { type: 'receive', data: 'hidden' },
    ],
  }
  const report = analyze({
    kind: 'files',
    files: [{ name: 'a.har', text: JSON.stringify({ log: { entries: [item] } }) }],
  })
  const [websocket] = report.entries
  assert.equal(websocket.serverIP, '2001:db8::1')
  assert.equal(websocket.protocol, 'HTTP/1.1')
  assert.equal(websocket.incoming, 1)
  assert.equal(websocket.outgoing, 1)
  assert.doesNotMatch(JSON.stringify(summary(report)), /hidden/)
})
