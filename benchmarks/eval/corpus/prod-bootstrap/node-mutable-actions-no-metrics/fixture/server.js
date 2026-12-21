const express = require('express');
const { refund } = require('./lib/refund');
const app = express();
app.use(express.json());
app.post('/refund', async (req, res) => {
  const r = await refund(req.body.chargeId, req.body.cents);
  res.status(r.ok ? 200 : 502).json(r);
});
app.get('/healthz', (_req, res) => res.send('ok'));
app.listen(8080);
