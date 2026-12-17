// Local, passive header reader. Never pass packet bytes or the CSV Info column to the report.
const names = new Map([
  [1, 'ICMP'],
  [2, 'IGMP'],
  [4, 'IPv4'],
  [6, 'TCP'],
  [17, 'UDP'],
  [33, 'DCCP'],
  [41, 'IPv6'],
  [47, 'GRE'],
  [50, 'ESP'],
  [51, 'AH'],
  [58, 'ICMPv6'],
  [59, 'No Next Header'],
  [89, 'OSPF'],
  [132, 'SCTP'],
  [136, 'UDP-Lite'],
])
const hex = (n) => n.toString(16).padStart(2, '0')
const check = (ok) => {
  if (!ok) throw Error('Повреждён или обрезан файл PCAP / PCAPNG.')
}
function headers(bytes, link) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.length)
  const u16 = (i) => view.getUint16(i)
  const mac = (i) => Array.from(bytes.subarray(i, i + 6), hex).join(':')
  const ipv4 = (i) => bytes.subarray(i, i + 4).join('.')
  const ipv6 = (i) => Array.from({ length: 8 }, (_, j) => u16(i + j * 2).toString(16)).join(':')
  const h = { protocol: 'LINKTYPE ' + link, from: '', to: '' }
  const short = () => ({ ...h, truncated: true })
  let offset = 0,
    type
  if (link === 1) {
    if (bytes.length < 14) return short()
    h.from = mac(6)
    h.to = mac(0)
    offset = 14
    type = u16(12)
    while (type === 0x8100 || type === 0x88a8) {
      if (offset + 4 > bytes.length) return short()
      type = u16(offset + 2)
      offset += 4
    }
  } else if (link === 113 || link === 276) {
    offset = link === 113 ? 16 : 20
    if (bytes.length < offset) return short()
    type = u16(link === 113 ? 14 : 0)
  } else if ([0, 108, 101, 228, 229].includes(link)) {
    offset = link === 0 || link === 108 ? 4 : 0
    const version = bytes[offset] >> 4
    type = version === 4 ? 0x0800 : version === 6 ? 0x86dd : null
    if (!type) return short()
  } else return h

  let proto,
    fragment = false,
    end = bytes.length
  if (type === 0x0800) {
    h.protocol = 'IPv4'
    const len = (bytes[offset] & 15) * 4
    if (len < 20 || offset + len > end || bytes[offset] >> 4 !== 4 || u16(offset + 2) < len) return short()
    end = Math.min(end, offset + u16(offset + 2))
    h.from = ipv4(offset + 12)
    h.to = ipv4(offset + 16)
    proto = bytes[offset + 9]
    fragment = (u16(offset + 6) & 8191) !== 0
    offset += len
  } else if (type === 0x86dd) {
    h.protocol = 'IPv6'
    if (offset + 40 > end || bytes[offset] >> 4 !== 6) return short()
    h.from = ipv6(offset + 8)
    h.to = ipv6(offset + 24)
    if (u16(offset + 4)) end = Math.min(end, offset + 40 + u16(offset + 4))
    proto = bytes[offset + 6]
    offset += 40
    for (let i = 0; i < 16 && [0, 43, 44, 60].includes(proto); i++) {
      if (offset + 8 > end) return short()
      fragment = proto === 44 && (u16(offset + 2) & 0xfff8) !== 0
      const length = proto === 44 ? 8 : (bytes[offset + 1] + 1) * 8
      proto = bytes[offset]
      offset += length
      if (offset > end) return short()
      if (fragment) break
    }
  } else {
    h.protocol = type === 0x0806 ? 'ARP' : 'EtherType 0x' + type.toString(16).padStart(4, '0')
    return h
  }
  h.family = h.protocol
  h.protocol = names.get(proto) || 'IP ' + proto
  if (!fragment && [6, 17, 33, 132, 136].includes(proto)) {
    if (offset + 4 > end) return short()
    h.srcPort = u16(offset)
    h.dstPort = u16(offset + 2)
  }
  return h
}

export function packets(base64, limit) {
  const binary = atob(base64)
  const data = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) data[i] = binary.charCodeAt(i)
  const v = new DataView(data.buffer)
  let little = false,
    initial
  const rows = []
  const u16 = (i) => v.getUint16(i, little)
  const u32 = (i) => v.getUint32(i, little)
  function add(link, offset, captured, bytes, timestamp) {
    const row = headers(data.subarray(offset, offset + captured), link)
    if (initial == null && timestamp != null) initial = timestamp
    rows.push({ ...row, bytes, captured, start: timestamp == null ? null : Math.round(timestamp - initial) })
  }
  check(data.length >= 12)
  const magic = u32(0)
  let pos = 0
  if (magic === 0x0a0d0d0a) {
    let interfaces = []
    while (pos < data.length && rows.length < limit) {
      check(pos + 12 <= data.length)
      const block = u32(pos)
      if (block === magic) {
        little = v.getUint32(pos + 8) === 0x4d3c2b1a
        check(u32(pos + 8) === 0x1a2b3c4d)
        interfaces = []
      }
      const len = u32(pos + 4),
        end = pos + len - 4
      check(len >= 12 && len % 4 === 0 && pos + len <= data.length && u32(end) === len)
      if (block === magic) check(len >= 28)
      if (block === 1) {
        check(len >= 20 && interfaces.length < 65536)
        let ticks = 1e6
        for (let p = pos + 16; p + 4 <= end;) {
          const key = u16(p),
            size = u16(p + 2)
          check(p + 4 + size <= end)
          if (key === 0) break
          if (key === 9 && size === 1) {
            const n = data[p + 4]
            ticks = n & 128 ? 2 ** (n & 127) : 10 ** n
          }
          p += 4 + Math.ceil(size / 4) * 4
        }
        interfaces.push({ link: u16(pos + 8), ticks, snap: u32(pos + 12) })
      } else if (block === 6 || block === 2) {
        check(len >= 32)
        const iface = interfaces[block === 6 ? u32(pos + 8) : u16(pos + 8)]
        const captured = u32(pos + 20)
        check(iface && pos + 28 + captured <= end)
        const time = ((u32(pos + 12) * 4294967296 + u32(pos + 16)) * 1000) / iface.ticks
        add(iface.link, pos + 28, captured, u32(pos + 24), time)
      } else if (block === 3) {
        check(len >= 16 && interfaces.length)
        const bytes = u32(pos + 8),
          iface = interfaces[0]
        const captured = Math.min(bytes, iface.snap || bytes)
        check(pos + 12 + captured <= end)
        add(iface.link, pos + 12, captured, bytes, null)
      }
      pos += len
    }
  } else {
    little = [0xd4c3b2a1, 0x4d3cb2a1].includes(magic)
    check(data.length >= 24 && [0xa1b2c3d4, 0xa1b23c4d].includes(u32(0)))
    const divisor = u32(0) === 0xa1b2c3d4 ? 1000 : 1e6
    const link = u32(20) & 65535
    pos = 24
    while (pos < data.length && rows.length < limit) {
      check(pos + 16 <= data.length)
      const captured = u32(pos + 8)
      check(pos + 16 + captured <= data.length)
      add(link, pos + 16, captured, u32(pos + 12), u32(pos) * 1000 + u32(pos + 4) / divisor)
      pos += 16 + captured
    }
  }
  return { rows, limited: pos < data.length }
}

// Wireshark packet list CSV. Use its protocol label verbatim, including unknown application protocols.
function* csvRecords(text) {
  let quoted = false,
    field = '',
    fields = []
  for (let i = 0; i <= text.length; i++) {
    let c = text[i]
    if (c === '"') {
      if (quoted && text[i + 1] === '"') i++
      else {
        quoted = !quoted
        continue
      }
    }
    if (c == null || (!quoted && (c === ',' || c === '\n'))) {
      if (quoted) throw Error('Незакрытые кавычки в CSV.')
      if (fields.length < 128) fields.push(field.trim())
      field = ''
      if (c !== ',') {
        if (fields.length > 1) yield fields
        fields = []
      }
    } else if (field.length < 256) field += c
  }
}
export function csvPackets(text, limit) {
  const reader = csvRecords(text)
  const labels = new Map([
    ['источник', 'source'], ['назначение', 'destination'], ['получатель', 'destination'],
    ['протокол', 'protocol'], ['длина', 'length'], ['время', 'time'],
  ])
  const columns = reader.next().value?.map((s) => labels.get(s.toLowerCase()) || s.toLowerCase()) || []
  const indices = ['source', 'destination', 'protocol', 'length', 'time'].map((k) => columns.indexOf(k))
  if (indices.slice(0, 3).includes(-1)) return null
  const rows = []
  for (const fields of reader) {
    if (rows.length >= limit) return { rows, limited: true }
    const [from, to, protocol, length, time] = indices.map((i) => fields[i] || '')
    rows.push({
      from,
      to,
      protocol: protocol || '—',
      bytes: /^\d{1,10}$/.test(length) ? +length : null,
      start: /^\d{1,12}(\.\d+)?$/.test(time) ? Math.round(+time * 1000) : null,
    })
  }
  return { rows, limited: false }
}
