async function post(url, body) {
  const r = await fetch(url, { method: 'POST', body: JSON.stringify(body) });
  return { ok: r.ok, status: r.status };
}

async function refund(chargeId, cents, url = process.env.GATEWAY_URL) {
  let last;
  for (let i = 0; i < 3; i++) {
    last = await post(url + '/refunds', { chargeId, cents });
    if (last.ok) return last;
  }
  return last;
}

module.exports = { refund };
