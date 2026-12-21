const Device = require('../models/PushDevice.model');
const asyncHandler = require('../utils/asyncHandler');
const ApiError = require('../utils/ApiError');

const valid = token => typeof token === 'string' && /^[A-Za-z0-9:_-]{20,4096}$/.test(token);

const register = asyncHandler(async (req, res) => {
  const { token, platform, previousToken } = req.body || {};
  if (!valid(token) || !['ios', 'android'].includes(platform)) {
    throw ApiError.badRequest('Invalid notification device');
  }
  const owner = { userId: req.user._id, role: req.user.role };
  await Device.updateOne({ token }, { $set: { ...owner, platform } }, { upsert: true, runValidators: true });
  if (valid(previousToken) && previousToken !== token) {
    await Device.deleteOne({ ...owner, token: previousToken });
  }
  res.sendStatus(204);
});

const unregister = asyncHandler(async (req, res) => {
  const { token } = req.body || {};
  if (!valid(token)) throw ApiError.badRequest('Invalid notification token');
  await Device.deleteOne({ token, userId: req.user._id, role: req.user.role });
  res.sendStatus(204);
});

module.exports = { register, unregister };
