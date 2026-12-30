// Small response & logging helpers shared across the proxy request handler and the model aggregator.

export function sendJson(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": Buffer.byteLength(body),
  });
  res.end(body);
}

export function formatQuotaSnap(key) {
  if (!key) return { quotaRequests: null, quotaTokens: null };
  const rMax = key.quota.maxRequests === null ? "∞" : String(key.quota.maxRequests);
  const tMax = key.quota.maxTokens === null ? "∞" : String(key.quota.maxTokens);
  return {
    quotaRequests: `${key.usage.requests}/${rMax}`,
    quotaTokens: `${key.usage.totalTokens}/${tMax}`,
  };
}
