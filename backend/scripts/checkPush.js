// Read-only diagnostics for the Firebase credentials used by the API.
// A dry run validates one recent customer device without delivering a notification.
require('dotenv').config();
const fs = require('fs');
const path = require('path');
const mongoose = require('mongoose');
const { applicationDefault, initializeApp, deleteApp } = require('firebase-admin/app');
const { getMessaging } = require('firebase-admin/messaging');
const PushDevice = require('../src/models/PushDevice.model');

async function main() {
  const projectId = process.env.FIREBASE_PROJECT_ID?.trim();
  const credentialFile = process.env.GOOGLE_APPLICATION_CREDENTIALS?.trim();
  const resolvedFile = credentialFile && path.resolve(credentialFile);
  const fileExists = !!resolvedFile && fs.existsSync(resolvedFile);
  console.log('Firebase project configured:', !!projectId);
  console.log('Credential file exists:', fileExists);
  if (credentialFile && !fileExists) {
    process.exitCode = 1;
    return;
  }
  if (fileExists) {
    try {
      const account = JSON.parse(fs.readFileSync(resolvedFile, 'utf8'));
      console.log('Credential project matches app:', account.project_id === projectId);
      console.log('Credential type is service account:', account.type === 'service_account');
    } catch (error) {
      console.log('Credential file could not be read:', error.code || error.name);
      process.exitCode = 1;
      return;
    }
  }
  if (!projectId) {
    process.exitCode = 1;
    return;
  }

  const app = initializeApp({ projectId, credential: applicationDefault() }, 'push-doctor');
  try {
    try {
      await app.options.credential.getAccessToken();
      console.log('Google credential token: OK');
    } catch (error) {
      console.log('Google credential token failed:', error.code || error.name);
      process.exitCode = 1;
      return;
    }

    await mongoose.connect(process.env.MONGODB_URI, { serverSelectionTimeoutMS: 10000 });
    const device = await PushDevice.findOne({ role: 'customer' })
      .sort({ updatedAt: -1 }).select('token').lean();
    if (!device) {
      console.log('Recent customer device: none registered');
      return;
    }
    try {
      await getMessaging(app).send({
        token: device.token,
        data: { event: 'tip', check: 'dry-run' },
      }, true);
      console.log('FCM dry run: OK');
    } catch (error) {
      console.log('FCM dry run failed:', error.code || error.name);
      process.exitCode = 1;
    }
  } finally {
    if (mongoose.connection.readyState !== 0) await mongoose.disconnect();
    await deleteApp(app);
  }
}

main().catch(error => {
  console.log('Push check failed:', error.code || error.name);
  process.exitCode = 1;
});
