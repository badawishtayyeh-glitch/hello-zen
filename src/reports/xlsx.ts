// Makes a small Excel file (.xlsx) with one sheet. An .xlsx is a zip of a few
// XML files; this writes them without compression, so no extra package is
// needed. Unlike a CSV, Arabic text, dates and numbers always open correctly,
// and a guest's comment can never run as a formula.

// day: "2026-12-25"; time: "2026-12-25 19:05"
export type Column = { title: string; kind: 'text' | 'number' | 'money' | 'day' | 'time'; width?: number }
export type Cell = string | number | null | undefined

const STYLE = { text: 0, number: 0, money: 2, day: 3, time: 4 } as const
const BOLD = 1

// eslint-disable-next-line no-control-regex -- XML does not allow these at all
const forbidden = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/g
const escape = (s: string) => s.replace(forbidden, '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')

function columnName(n: number): string {
  return n < 26 ? String.fromCharCode(65 + n) : columnName(Math.floor(n / 26) - 1) + String.fromCharCode(65 + (n % 26))
}
// Excel counts days since 30 December 1899.
const serial = (s: string) => Date.parse(`${s.replace(' ', 'T')}${s.length > 10 ? '' : 'T00:00'}Z`) / 86_400_000 + 25_569

function cellXml(ref: string, v: Cell, kind: Column['kind'], style: number): string {
  if (v === null || v === undefined || v === '') return ''
  if (kind === 'text') return `<c r="${ref}" s="${style}" t="inlineStr"><is><t xml:space="preserve">${escape(String(v).slice(0, 32_000))}</t></is></c>`
  return `<c r="${ref}" s="${style}"><v>${kind === 'day' || kind === 'time' ? serial(String(v)) : Number(v)}</v></c>`
}

export function makeXlsx(sheetName: string, columns: Column[], rows: Cell[][], rightToLeft: boolean): Blob {
  const row = (n: number, cells: string[]) => `<row r="${n}">${cells.join('')}</row>`
  const sheet = [
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">',
    `<sheetViews><sheetView workbookViewId="0"${rightToLeft ? ' rightToLeft="1"' : ''}><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>`,
    `<cols>${columns.map((c, i) => `<col min="${i + 1}" max="${i + 1}" width="${c.width ?? 16}" customWidth="1"/>`).join('')}</cols><sheetData>`,
    row(1, columns.map((c, i) => cellXml(`${columnName(i)}1`, c.title, 'text', BOLD))),
    ...rows.map((r, y) => row(y + 2, r.map((v, i) => cellXml(`${columnName(i)}${y + 2}`, v, columns[i].kind, STYLE[columns[i].kind])))),
    '</sheetData></worksheet>',
  ]
  const xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
  const office = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
  const pack = 'http://schemas.openxmlformats.org/package/2006'
  const type = 'application/vnd.openxmlformats-officedocument.spreadsheetml'
  const name = escape(sheetName.replace(/[\\/?*[\]:]/g, ' ').slice(0, 31))
  return zip([
    ['[Content_Types].xml', `${xml}<Types xmlns="${pack}/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="${type}.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="${type}.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="${type}.styles+xml"/></Types>`],
    ['_rels/.rels', `${xml}<Relationships xmlns="${pack}/relationships"><Relationship Id="rId1" Type="${office}/officeDocument" Target="xl/workbook.xml"/></Relationships>`],
    ['xl/workbook.xml', `${xml}<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="${office}"><sheets><sheet name="${name}" sheetId="1" r:id="rId1"/></sheets></workbook>`],
    ['xl/_rels/workbook.xml.rels', `${xml}<Relationships xmlns="${pack}/relationships"><Relationship Id="rId1" Type="${office}/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="${office}/styles" Target="styles.xml"/></Relationships>`],
    ['xl/styles.xml', `${xml}<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="3"><numFmt numFmtId="164" formatCode="#,##0.00#"/><numFmt numFmtId="165" formatCode="yyyy\\-mm\\-dd"/><numFmt numFmtId="166" formatCode="yyyy\\-mm\\-dd\\ hh:mm"/></numFmts><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="5"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="166" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>`],
    ['xl/worksheets/sheet1.xml', sheet.join('')],
  ])
}

// ---------------------------------------------------------------------------
// The zip around it
// ---------------------------------------------------------------------------
const crcTable = Uint32Array.from({ length: 256 }, (_, n) => {
  let c = n
  for (let k = 0; k < 8; k++) c = c & 1 ? (c >>> 1) ^ 0xedb88320 : c >>> 1
  return c
})
function crc32(data: Uint8Array): number {
  let c = 0xffffffff
  for (const b of data) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8)
  return (c ^ 0xffffffff) >>> 0
}
// Numbers of 2 or 4 bytes, lowest byte first, as zip files want them.
function bytes(...fields: [2 | 4, number][]): Uint8Array<ArrayBuffer> {
  const view = new DataView(new ArrayBuffer(fields.reduce((n, [size]) => n + size, 0)))
  let at = 0
  for (const [size, v] of fields) { if (size === 2) view.setUint16(at, v, true); else view.setUint32(at, v, true); at += size }
  return new Uint8Array(view.buffer)
}
function zip(files: [string, string][]): Blob {
  const text = new TextEncoder()
  const body: Uint8Array<ArrayBuffer>[] = []
  const list: Uint8Array<ArrayBuffer>[] = []
  let at = 0
  for (const [path, content] of files) {
    const name = text.encode(path), data = text.encode(content)
    // Version 2.0, names in UTF-8, stored as is, dated 1 January 1980.
    const about: [2 | 4, number][] = [[2, 20], [2, 0x0800], [2, 0], [2, 0], [2, 0x21], [4, crc32(data)], [4, data.length], [4, data.length], [2, name.length], [2, 0]]
    const head = bytes([4, 0x04034b50], ...about)
    body.push(head, name, data)
    list.push(bytes([4, 0x02014b50], [2, 20], ...about, [2, 0], [2, 0], [2, 0], [4, 0], [4, at]), name)
    at += head.length + name.length + data.length
  }
  const listSize = list.reduce((n, x) => n + x.length, 0)
  const end = bytes([4, 0x06054b50], [2, 0], [2, 0], [2, files.length], [2, files.length], [4, listSize], [4, at], [2, 0])
  return new Blob([...body, ...list, end], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' })
}

export function saveFile(blob: Blob, fileName: string) {
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  a.download = fileName
  a.click()
  setTimeout(() => URL.revokeObjectURL(url), 60_000)
}
