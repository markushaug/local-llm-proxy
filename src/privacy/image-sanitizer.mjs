// Lossless, sub-millisecond EXIF / XMP / IPTC / comment metadata stripper for Base64 PNG & JPEG images.
// Operates directly on chunk/marker framing without decoding or re-encoding pixels.

const PNG_SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const PNG_STRIP_CHUNKS = new Set(["eXIf", "tEXt", "zTXt", "iTXt", "tIME"]);

export function stripPngMetadata(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 24) return { buffer: buf, strippedBytes: 0 };
  if (!buf.subarray(0, 8).equals(PNG_SIG)) return { buffer: buf, strippedBytes: 0 };

  const out = [PNG_SIG];
  let offset = 8;
  let strippedBytes = 0;

  while (offset + 12 <= buf.length) {
    const length = buf.readUInt32BE(offset);
    const chunkTotal = 12 + length;
    if (offset + chunkTotal > buf.length) {
      // Malformed PNG — return original untouched rather than corrupting image
      return { buffer: buf, strippedBytes: 0 };
    }
    const type = buf.subarray(offset + 4, offset + 8).toString("ascii");
    if (PNG_STRIP_CHUNKS.has(type)) {
      strippedBytes += chunkTotal;
    } else {
      out.push(buf.subarray(offset, offset + chunkTotal));
    }
    offset += chunkTotal;
    if (type === "IEND") {
      break;
    }
  }

  if (strippedBytes === 0) return { buffer: buf, strippedBytes: 0 };
  return { buffer: Buffer.concat(out), strippedBytes };
}

export function stripJpegMetadata(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 4) return { buffer: buf, strippedBytes: 0 };
  if (buf[0] !== 0xff || buf[1] !== 0xd8) return { buffer: buf, strippedBytes: 0 };

  const out = [buf.subarray(0, 2)]; // SOI (FF D8)
  let offset = 2;
  let strippedBytes = 0;

  while (offset + 2 <= buf.length) {
    if (buf[offset] !== 0xff) {
      return { buffer: buf, strippedBytes: 0 };
    }
    // Skip any 0xFF fill bytes
    let markerPos = offset + 1;
    while (markerPos < buf.length && buf[markerPos] === 0xff) {
      markerPos += 1;
    }
    if (markerPos >= buf.length) break;
    const marker = buf[markerPos];

    // SOS (Start of Scan, FF DA) or EOI (FF D9): rest of buffer is entropy-coded pixel data
    if (marker === 0xda || marker === 0xd9) {
      out.push(buf.subarray(offset));
      offset = buf.length;
      break;
    }

    // Standalone markers without length (RST0-RST7, TEM)
    if ((marker >= 0xd0 && marker <= 0xd7) || marker === 0x01) {
      out.push(buf.subarray(offset, markerPos + 1));
      offset = markerPos + 1;
      continue;
    }

    if (markerPos + 3 > buf.length) {
      return { buffer: buf, strippedBytes: 0 };
    }
    const segLen = buf.readUInt16BE(markerPos + 1);
    if (segLen < 2 || markerPos + 1 + segLen > buf.length) {
      return { buffer: buf, strippedBytes: 0 };
    }

    const segEnd = markerPos + 1 + segLen;
    // Strip APP1 (0xE1: EXIF & XMP), APP12 (0xEC: Picture Info), APP13 (0xED: Photoshop/IPTC), and COM (0xFE: Comment)
    const shouldStrip =
      marker === 0xe1 || marker === 0xec || marker === 0xed || marker === 0xfe;

    if (shouldStrip) {
      strippedBytes += segEnd - offset;
    } else {
      out.push(buf.subarray(offset, segEnd));
    }
    offset = segEnd;
  }

  if (strippedBytes === 0) return { buffer: buf, strippedBytes: 0 };
  return { buffer: Buffer.concat(out), strippedBytes };
}

export function stripBase64ImageMetadata(base64Data, mimeType = "") {
  if (!base64Data || typeof base64Data !== "string" || base64Data.length < 32) {
    return { data: base64Data, strippedBytes: 0 };
  }
  const lowerMime = String(mimeType || "").toLowerCase();
  const isPng = lowerMime.includes("png") || base64Data.startsWith("iVBORw0KGgo");
  const isJpeg =
    lowerMime.includes("jpeg") || lowerMime.includes("jpg") || base64Data.startsWith("/9j/");
  if (!isPng && !isJpeg) {
    return { data: base64Data, strippedBytes: 0 };
  }

  let buf;
  try {
    buf = Buffer.from(base64Data, "base64");
  } catch {
    return { data: base64Data, strippedBytes: 0 };
  }

  const res = isPng ? stripPngMetadata(buf) : stripJpegMetadata(buf);
  if (res.strippedBytes <= 0) {
    return { data: base64Data, strippedBytes: 0 };
  }
  return {
    data: res.buffer.toString("base64"),
    strippedBytes: res.strippedBytes,
  };
}

const DATA_URL_RE = /^data:(image\/(?:png|jpeg|jpg));base64,([A-Za-z0-9+/=\s]+)$/i;

export function stripDataUrlMetadata(urlStr) {
  if (typeof urlStr !== "string" || !urlStr.startsWith("data:image/")) {
    return { url: urlStr, strippedBytes: 0 };
  }
  const m = urlStr.match(DATA_URL_RE);
  if (!m) return { url: urlStr, strippedBytes: 0 };
  const mime = m[1];
  const cleanB64 = m[2].replace(/\s+/g, "");
  const res = stripBase64ImageMetadata(cleanB64, mime);
  if (res.strippedBytes <= 0) return { url: urlStr, strippedBytes: 0 };
  return {
    url: `data:${mime};base64,${res.data}`,
    strippedBytes: res.strippedBytes,
  };
}
