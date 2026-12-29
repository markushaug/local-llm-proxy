import http from "node:http";
import https from "node:https";
import net from "node:net";
import { Readable } from "node:stream";
import tls from "node:tls";
import zlib from "node:zlib";

const SUPPORTED_PROTOCOLS = new Set(["http:", "https:", "socks5:", "socks5h:"]);

export function parseOutboundProxyUrl(raw) {
  const trimmed = String(raw || "").trim();
  if (!trimmed) {
    throw new Error("Proxy URL cannot be empty");
  }
  const withScheme = /^[a-z0-9+.-]+:\/\//i.test(trimmed) ? trimmed : `http://${trimmed}`;
  let parsed;
  try {
    parsed = new URL(withScheme);
  } catch {
    throw new Error("Invalid proxy URL (expected http://, https://, or socks5://host:port)");
  }
  if (!SUPPORTED_PROTOCOLS.has(parsed.protocol)) {
    throw new Error(`Unsupported proxy protocol '${parsed.protocol}'. Use http://, https://, or socks5://`);
  }
  if (!parsed.hostname) {
    throw new Error("Proxy URL must include a hostname or IP address");
  }
  const port = parsed.port
    ? Number(parsed.port)
    : parsed.protocol === "https:"
      ? 443
      : parsed.protocol.startsWith("socks5")
        ? 1080
        : 8080;
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error("Invalid proxy port");
  }
  return {
    normalized: withScheme,
    protocol: parsed.protocol,
    hostname: parsed.hostname,
    port,
    username: parsed.username ? decodeURIComponent(parsed.username) : "",
    password: parsed.password ? decodeURIComponent(parsed.password) : "",
  };
}

export function maskProxyUrl(raw) {
  try {
    const info = parseOutboundProxyUrl(raw);
    const auth = info.username || info.password ? "•••@" : "";
    return `${info.protocol}//${auth}${info.hostname}:${info.port}`;
  } catch {
    return "configured";
  }
}

function connectHttpTunnel(proxy, targetHost, targetPort) {
  return new Promise((resolve, reject) => {
    const socket =
      proxy.protocol === "https:"
        ? tls.connect({ host: proxy.hostname, port: proxy.port, servername: proxy.hostname })
        : net.connect({ host: proxy.hostname, port: proxy.port });

    const onError = (err) => {
      socket.destroy();
      reject(new Error(`Proxy connection failed: ${err.message}`));
    };
    socket.once("error", onError);

    const onConnect = () => {
      const headers = [
        `CONNECT ${targetHost}:${targetPort} HTTP/1.1`,
        `Host: ${targetHost}:${targetPort}`,
        `Proxy-Connection: Keep-Alive`,
      ];
      if (proxy.username || proxy.password) {
        const creds = Buffer.from(`${proxy.username}:${proxy.password}`).toString("base64");
        headers.push(`Proxy-Authorization: Basic ${creds}`);
      }
      socket.write(`${headers.join("\r\n")}\r\n\r\n`);

      let headerBuf = Buffer.alloc(0);
      const onData = (chunk) => {
        headerBuf = Buffer.concat([headerBuf, chunk]);
        const endIdx = headerBuf.indexOf("\r\n\r\n");
        if (endIdx === -1) {
          if (headerBuf.length > 16384) {
            socket.destroy();
            reject(new Error("Proxy CONNECT response headers too large"));
          }
          return;
        }
        socket.removeListener("data", onData);
        socket.removeListener("error", onError);

        const statusLine = headerBuf.subarray(0, endIdx).toString("utf8").split("\r\n")[0] || "";
        const match = statusLine.match(/^HTTP\/\d\.\d\s+(\d{3})/);
        const statusCode = match ? Number(match[1]) : 0;
        if (statusCode !== 200) {
          socket.destroy();
          return reject(new Error(`Proxy CONNECT rejected: ${statusLine || "unknown error"}`));
        }

        const leftover = headerBuf.subarray(endIdx + 4);
        if (leftover.length > 0) {
          socket.unshift(leftover);
        }
        resolve(socket);
      };
      socket.on("data", onData);
    };

    if (proxy.protocol === "https:") {
      socket.once("secureConnect", onConnect);
    } else {
      socket.once("connect", onConnect);
    }
  });
}

function readExact(socket, length) {
  return new Promise((resolve, reject) => {
    let buf = Buffer.alloc(0);
    const cleanup = () => {
      socket.removeListener("data", onData);
      socket.removeListener("error", onError);
      socket.removeListener("end", onEnd);
    };
    const onError = (err) => {
      cleanup();
      reject(err);
    };
    const onEnd = () => {
      cleanup();
      reject(new Error("SOCKS5 proxy closed connection unexpectedly"));
    };
    const onData = (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      if (buf.length >= length) {
        cleanup();
        const result = buf.subarray(0, length);
        const rest = buf.subarray(length);
        if (rest.length > 0) socket.unshift(rest);
        resolve(result);
      }
    };
    socket.on("data", onData);
    socket.once("error", onError);
    socket.once("end", onEnd);
  });
}

async function connectSocks5Tunnel(proxy, targetHost, targetPort) {
  const socket = await new Promise((resolve, reject) => {
    const s = net.connect({ host: proxy.hostname, port: proxy.port });
    s.once("connect", () => resolve(s));
    s.once("error", (err) => reject(new Error(`SOCKS5 connect failed: ${err.message}`)));
  });

  try {
    const hasAuth = Boolean(proxy.username || proxy.password);
    socket.write(hasAuth ? Buffer.from([0x05, 0x02, 0x00, 0x02]) : Buffer.from([0x05, 0x01, 0x00]));

    const greeting = await readExact(socket, 2);
    if (greeting[0] !== 0x05) throw new Error("Invalid SOCKS5 proxy response");

    if (greeting[1] === 0x02) {
      if (!hasAuth) throw new Error("SOCKS5 proxy requires username/password");
      const uBuf = Buffer.from(proxy.username, "utf8");
      const pBuf = Buffer.from(proxy.password, "utf8");
      if (uBuf.length > 255 || pBuf.length > 255) {
        throw new Error("SOCKS5 credentials too long");
      }
      socket.write(Buffer.concat([Buffer.from([0x01, uBuf.length]), uBuf, Buffer.from([pBuf.length]), pBuf]));
      const authReply = await readExact(socket, 2);
      if (authReply[1] !== 0x00) throw new Error("SOCKS5 proxy authentication failed");
    } else if (greeting[1] !== 0x00) {
      throw new Error("SOCKS5 proxy rejected authentication method");
    }

    // Use ATYP = 0x03 (domain name) so DNS resolves through the proxy
    const hostBuf = Buffer.from(targetHost, "utf8");
    const portBuf = Buffer.alloc(2);
    portBuf.writeUInt16BE(targetPort, 0);
    socket.write(Buffer.concat([Buffer.from([0x05, 0x01, 0x00, 0x03, hostBuf.length]), hostBuf, portBuf]));

    const head = await readExact(socket, 4);
    if (head[0] !== 0x05 || head[1] !== 0x00) {
      throw new Error(`SOCKS5 CONNECT failed (code 0x${head[1].toString(16)})`);
    }

    const atyp = head[3];
    if (atyp === 0x01) {
      await readExact(socket, 4 + 2);
    } else if (atyp === 0x04) {
      await readExact(socket, 16 + 2);
    } else if (atyp === 0x03) {
      const lenBuf = await readExact(socket, 1);
      await readExact(socket, lenBuf[0] + 2);
    } else {
      throw new Error("Unsupported SOCKS5 address type");
    }

    return socket;
  } catch (err) {
    socket.destroy();
    throw err;
  }
}

export function createTunneledFetch(proxyUrl) {
  const proxy = parseOutboundProxyUrl(proxyUrl);

  return async function tunneledFetch(input, init = {}) {
    const targetUrl = input instanceof URL ? input : new URL(String(input));
    const isHttpsTarget = targetUrl.protocol === "https:";
    const targetHost = targetUrl.hostname;
    const targetPort = targetUrl.port ? Number(targetUrl.port) : isHttpsTarget ? 443 : 80;
    const method = (init.method || "GET").toUpperCase();

    const outHeaders = {};
    if (init.headers) {
      const h = new Headers(init.headers);
      for (const [k, v] of h.entries()) {
        outHeaders[k] = v;
      }
    }
    if (!outHeaders["host"]) {
      outHeaders["host"] = targetUrl.host;
    }

    let bodyBuf = null;
    if (init.body !== undefined && init.body !== null) {
      if (Buffer.isBuffer(init.body)) {
        bodyBuf = init.body;
      } else if (init.body instanceof Uint8Array) {
        bodyBuf = Buffer.from(init.body);
      } else if (typeof init.body === "string") {
        bodyBuf = Buffer.from(init.body, "utf8");
      } else {
        bodyBuf = Buffer.from(String(init.body), "utf8");
      }
      if (!outHeaders["content-length"]) {
        outHeaders["content-length"] = String(bodyBuf.length);
      }
    }

    // Direct HTTP proxy forwarding for plain `http://` targets when using HTTP proxy
    if (!isHttpsTarget && (proxy.protocol === "http:" || proxy.protocol === "https:")) {
      const mod = proxy.protocol === "https:" ? https : http;
      if (proxy.username || proxy.password) {
        const creds = Buffer.from(`${proxy.username}:${proxy.password}`).toString("base64");
        outHeaders["proxy-authorization"] = `Basic ${creds}`;
      }
      return sendNodeRequest(mod, {
        hostname: proxy.hostname,
        port: proxy.port,
        method,
        path: targetUrl.toString(),
        headers: outHeaders,
      }, bodyBuf, init.signal);
    }

    // Tunnel via HTTP CONNECT or SOCKS5
    const rawSocket = proxy.protocol.startsWith("socks5")
      ? await connectSocks5Tunnel(proxy, targetHost, targetPort)
      : await connectHttpTunnel(proxy, targetHost, targetPort);

    if (isHttpsTarget) {
      const tlsSocket = tls.connect({
        socket: rawSocket,
        servername: net.isIP(targetHost) ? undefined : targetHost,
      });
      await new Promise((resolve, reject) => {
        tlsSocket.once("secureConnect", resolve);
        tlsSocket.once("error", reject);
      });

      return sendNodeRequest(
        https,
        {
          hostname: targetHost,
          port: targetPort,
          method,
          path: `${targetUrl.pathname}${targetUrl.search}`,
          headers: outHeaders,
          createConnection: () => tlsSocket,
          agent: false,
        },
        bodyBuf,
        init.signal
      );
    }

    return sendNodeRequest(
      http,
      {
        hostname: targetHost,
        port: targetPort,
        method,
        path: `${targetUrl.pathname}${targetUrl.search}`,
        headers: outHeaders,
        createConnection: () => rawSocket,
        agent: false,
      },
      bodyBuf,
      init.signal
    );
  };
}

const sharedHttpAgent = new http.Agent({ keepAlive: true, maxSockets: 64 });
const sharedHttpsAgent = new https.Agent({ keepAlive: true, maxSockets: 64 });

function normalizeBodyBuffer(body) {
  if (body === undefined || body === null) return null;
  if (Buffer.isBuffer(body)) return body;
  if (body instanceof Uint8Array) return Buffer.from(body);
  if (typeof body === "string") return Buffer.from(body, "utf8");
  return Buffer.from(String(body), "utf8");
}

/**
 * Direct `node:http` / `node:https` fetch that sends ONLY explicit headers on the wire
 * (zero Undici `user-agent: node`, `sec-fetch-mode: cors`, or `accept-language: *` injection).
 */
export function createDirectFetch() {
  return async function directFetch(input, init = {}, _depth = 0) {
    const targetUrl = input instanceof URL ? input : new URL(String(input));
    const isHttpsTarget = targetUrl.protocol === "https:";
    const targetHost = targetUrl.hostname;
    const targetPort = targetUrl.port ? Number(targetUrl.port) : isHttpsTarget ? 443 : 80;
    const method = (init.method || "GET").toUpperCase();

    const outHeaders = {};
    if (init.headers) {
      const h = new Headers(init.headers);
      for (const [k, v] of h.entries()) {
        outHeaders[k] = v;
      }
    }
    if (!outHeaders["host"]) {
      outHeaders["host"] = targetUrl.host;
    }

    const bodyBuf = normalizeBodyBuffer(init.body);
    if (bodyBuf !== null && !outHeaders["content-length"]) {
      outHeaders["content-length"] = String(bodyBuf.length);
    }

    const res = await sendNodeRequest(
      isHttpsTarget ? https : http,
      {
        hostname: targetHost,
        port: targetPort,
        method,
        path: `${targetUrl.pathname}${targetUrl.search}`,
        headers: outHeaders,
        agent: isHttpsTarget ? sharedHttpsAgent : false,
      },
      bodyBuf,
      init.signal
    );

    if (
      init.redirect !== "manual" &&
      _depth < 5 &&
      (res.status === 301 || res.status === 302 || res.status === 303 || res.status === 307 || res.status === 308)
    ) {
      const loc = res.headers.get("location");
      if (loc) {
        try {
          await res.arrayBuffer();
        } catch {}
        const nextUrl = new URL(loc, targetUrl);
        const nextInit =
          res.status === 303 || ((res.status === 301 || res.status === 302) && method === "POST")
            ? { ...init, method: "GET", body: undefined }
            : init;
        return directFetch(nextUrl, nextInit, _depth + 1);
      }
    }

    return res;
  };
}

function sendNodeRequest(mod, options, bodyBuf, signal) {
  return new Promise((resolve, reject) => {
    const req = mod.request(options, (res) => {
      const resHeaders = new Headers();
      for (const [k, v] of Object.entries(res.headers)) {
        if (v === undefined) continue;
        if (Array.isArray(v)) {
          for (const item of v) resHeaders.append(k, item);
        } else {
          resHeaders.set(k, v);
        }
      }
      const status = res.statusCode || 502;
      const noBody = status === 204 || status === 304 || options.method === "HEAD";

      let stream = res;
      if (!noBody) {
        const enc = String(res.headers["content-encoding"] || "").toLowerCase().trim();
        if (enc === "gzip" || enc === "x-gzip") {
          stream = res.pipe(zlib.createGunzip());
          resHeaders.delete("content-encoding");
          resHeaders.delete("content-length");
        } else if (enc === "deflate") {
          stream = res.pipe(zlib.createInflate());
          resHeaders.delete("content-encoding");
          resHeaders.delete("content-length");
        } else if (enc === "br") {
          stream = res.pipe(zlib.createBrotliDecompress());
          resHeaders.delete("content-encoding");
          resHeaders.delete("content-length");
        }
      }

      const bodyStream = noBody ? null : Readable.toWeb(stream);

      resolve(
        new Response(bodyStream, {
          status,
          statusText: res.statusMessage || "",
          headers: resHeaders,
        })
      );
    });

    req.once("error", reject);

    if (signal) {
      if (signal.aborted) {
        req.destroy(new Error("Request aborted"));
        return reject(new Error("Request aborted"));
      }
      signal.addEventListener("abort", () => req.destroy(new Error("Request aborted")), { once: true });
    }

    if (bodyBuf && bodyBuf.length > 0) {
      req.write(bodyBuf);
    }
    req.end();
  });
}
