const mongoose = require('mongoose');

// A token follows the currently signed-in account on a shared installation.
const schema = new mongoose.Schema({
  token: { type: String, required: true, unique: true },
  userId: { type: mongoose.Schema.Types.ObjectId, required: true },
  role: { type: String, enum: ['customer', 'driver'], required: true },
  platform: { type: String, enum: ['android', 'ios'], required: true },
}, { timestamps: true });
schema.index({ role: 1, userId: 1 });
schema.index({ updatedAt: 1 }, { expireAfterSeconds: 60 * 60 * 24 * 90 });
module.exports = mongoose.model('PushDevice', schema);
