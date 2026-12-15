const rateLimit = require('express-rate-limit');
const { verifyAccessToken } = require('../services/auth.service');

// Mobile clients share carrier IPs. Only signed, unexpired credentials can
// select an account bucket. Route middleware still authorizes each request.
module.exports = function apiRateLimit(production = process.env.NODE_ENV === 'production') {
  const options = {
    max: production ? 100 : 10000,
    standardHeaders: true,
    legacyHeaders: false,
    message: { success: false, message: 'Too many requests. Please try again later.' },
  };
  const byIp = rateLimit({ ...options, windowMs: 15 * 60 * 1000 });
  const byAccount = rateLimit({
    ...options,
    windowMs: 60 * 1000,
    keyGenerator: req => req.rateLimitAccount,
  });
  return (req, res, next) => {
    const token = /^Bearer (\S+)$/i.exec(req.get('authorization') || '');
    if (token) {
      try {
        const { role, id } = verifyAccessToken(token[1]);
        if (role && id) req.rateLimitAccount = role + ':' + id;
      } catch {
        // Invalid credentials share the anonymous IP limit.
      }
    }
    return req.rateLimitAccount ? byAccount(req, res, next) : byIp(req, res, next);
  };
};
