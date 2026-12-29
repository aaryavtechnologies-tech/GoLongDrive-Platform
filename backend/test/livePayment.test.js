const test = require('node:test');
const assert = require('node:assert/strict');
const axios = require('axios');
const Setting = require('../src/models/Setting.model');
const Payment = require('../src/models/Payment.model');
const { gatewayAdapter, verifyPaymentTransaction } = require('../src/services/payment.service');

test('live checkout never falls back to a simulated order or signature', async t => {
  const before = {
    mode: process.env.NODE_ENV,
    id: process.env.RAZORPAY_KEY_ID,
    secret: process.env.RAZORPAY_KEY_SECRET,
  };
  t.after(() => {
    for (const [name, value] of [
      ['NODE_ENV', before.mode],
      ['RAZORPAY_KEY_ID', before.id],
      ['RAZORPAY_KEY_SECRET', before.secret],
    ]) {
      if (value === undefined) delete process.env[name];
      else process.env[name] = value;
    }
  });
  process.env.NODE_ENV = 'production';
  process.env.RAZORPAY_KEY_ID = 'rzp_live_example';
  process.env.RAZORPAY_KEY_SECRET = 'matching-secret';
  t.mock.method(Setting, 'findOne', async () => null);
  t.mock.method(axios, 'post', async () => { throw new Error('Gateway unavailable'); });

  await assert.rejects(gatewayAdapter.createOrder(10000, 'INR', 'receipt-1'),
    /Razorpay order creation failed/);
  assert.equal(await gatewayAdapter.verifyPayment('order_123', 'pay_123', 'sig_test_valid'), false);
  assert.equal(await gatewayAdapter.verifyPayment('order_123', 'pay_123', 'sig_verified_demo'), false);

  t.mock.method(Payment, 'findOne', async () => ({
    paymentStatus: 'Pending',
    gatewayResponse: { orderId: 'order_recorded', isRealGateway: true },
  }));
  await assert.rejects(verifyPaymentTransaction('PAY-1', 'order_other', 'pay_123', '0'.repeat(64)),
    /does not match/);
});
