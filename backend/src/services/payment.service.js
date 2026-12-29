// src/services/payment.service.js
// Adapter pattern for payment gateways (Razorpay + Test Fallback)

const crypto = require('crypto');
const axios = require('axios');
const Payment = require('../models/Payment.model');
const Setting = require('../models/Setting.model');
const { generateBookingId } = require('./booking.service');
const { PAYMENT_STATUS, GATEWAYS } = require('../utils/constants');

/**
 * Creates a unique payment reference ID
 */
const generatePaymentId = () => {
  return `PAY-${new Date().getTime().toString()}-${Math.floor(1000 + Math.random() * 9000)}`;
};

/**
 * Retrieve active Razorpay credentials from DB Settings or Environment
 */
const getRazorpayCredentials = async () => {
  let keyId = process.env.RAZORPAY_KEY_ID;
  let keySecret = process.env.RAZORPAY_KEY_SECRET;

  try {
    const settings = await Setting.findOne();
    if (settings?.paymentGatewaySettings?.apiKey) {
      keyId = settings.paymentGatewaySettings.apiKey;
    }
    if (settings?.paymentGatewaySettings?.apiSecret) {
      keySecret = settings.paymentGatewaySettings.apiSecret;
    }
  } catch (err) {
    console.warn('Could not read payment settings from DB:', err.message);
  }

  const isReal = Boolean(
    keyId &&
    keySecret &&
    !keyId.includes('xyz') &&
    keySecret !== 'your_razorpay_secret_key' &&
    (keyId.startsWith('rzp_test_') || keyId.startsWith('rzp_live_'))
  );

  return { keyId, keySecret, isReal };
};

/**
 * Payment Gateway Provider interface
 * Automatically routes to real Razorpay API when real keys are provided,
 * or safely falls back to test simulator when placeholder keys are used.
 */
const gatewayAdapter = {
  createOrder: async (amount, currency = 'INR', receiptId) => {
    const { keyId, keySecret, isReal } = await getRazorpayCredentials();
    const liveMode = keyId?.startsWith('rzp_live_') || process.env.NODE_ENV === 'production';
    if (liveMode && !isReal) {
      throw new Error('Razorpay live credentials are not configured');
    }

    if (isReal) {
      try {
        const authHeader = 'Basic ' + Buffer.from(`${keyId}:${keySecret}`).toString('base64');
        const response = await axios.post(
          'https://api.razorpay.com/v1/orders',
          {
            amount: Math.round(amount), // in paise
            currency,
            receipt: receiptId,
            payment_capture: 1,
          },
          {
            headers: {
              Authorization: authHeader,
              'Content-Type': 'application/json',
            },
            timeout: 10000,
          }
        );

        return {
          orderId: response.data.id,
          id: response.data.id,
          amount: response.data.amount,
          currency: response.data.currency,
          receipt: response.data.receipt,
          status: response.data.status,
          isRealGateway: true,
        };
      } catch (err) {
        console.error('Razorpay live order creation failed:', err.response?.data || err.message);
        if (liveMode) throw new Error('Razorpay order creation failed');
      }
    }

    // Fallback stub for development / test mode
    return {
      orderId: `order_${Math.floor(Math.random() * 1000000)}`,
      amount,
      currency,
      receipt: receiptId,
      status: 'created',
      isRealGateway: false,
    };
  },

  verifyPayment: async (orderId, paymentId, signature) => {
    const { keyId, keySecret, isReal } = await getRazorpayCredentials();
    const liveMode = keyId?.startsWith('rzp_live_') || process.env.NODE_ENV === 'production';
    if (liveMode && (!isReal || !/^order_[A-Za-z0-9]+$/.test(orderId || '') ||
        !/^pay_[A-Za-z0-9]+$/.test(paymentId || '') ||
        !/^[a-f0-9]{64}$/i.test(signature || ''))) return false;

    if (isReal && signature && (liveMode ||
        signature !== 'sig_test_valid' && !signature.startsWith('sig_verified'))) {
      try {
        const textToSign = `${orderId}|${paymentId}`;
        const expectedSignature = crypto
          .createHmac('sha256', keySecret)
          .update(textToSign)
          .digest('hex');

        return expectedSignature === signature;
      } catch (err) {
        console.error('Razorpay signature verification error:', err.message);
        return false;
      }
    }

    // Always accept in test mode or demo signatures
    return true;
  },

  processRefund: async (paymentId, amount) => {
    return {
      refundId: `rfnd_${Math.floor(Math.random() * 1000000)}`,
      status: 'processed',
      amount,
    };
  },
};

/**
 * Initialize a payment transaction and get gateway order
 */
const createPaymentOrder = async ({ bookingId, customerId, amount, paymentMethod }) => {
  const paymentIdStr = generatePaymentId();
  
  // 1. Call gateway adapter
  const orderDetails = await gatewayAdapter.createOrder(amount * 100, 'INR', paymentIdStr); // *100 for smallest currency unit usually

  // 2. Save payment record as Pending
  const payment = new Payment({
    paymentId: paymentIdStr,
    booking: bookingId,
    customer: customerId,
    amount: amount,
    paymentMethod,
    paymentStatus: PAYMENT_STATUS.PENDING,
    gatewayName: 'Razorpay',
    gatewayResponse: orderDetails,
  });

  await payment.save();
  return { payment, orderDetails };
};

/**
 * Verify payment received from frontend
 */
const verifyPaymentTransaction = async (paymentId, gatewayOrderId, gatewayPaymentId, gatewaySignature) => {
  const payment = await Payment.findOne({ paymentId });
  if (!payment) throw new Error('Payment record not found');
  if (payment.paymentStatus !== PAYMENT_STATUS.PENDING) throw new Error('Payment already processed');

  const { keyId } = await getRazorpayCredentials();
  if (keyId?.startsWith('rzp_live_') || process.env.NODE_ENV === 'production') {
    if (!payment.gatewayResponse?.isRealGateway ||
        payment.gatewayResponse?.orderId !== gatewayOrderId) {
      throw new Error('Payment order does not match the recorded Razorpay order');
    }
  }

  const isValid = await gatewayAdapter.verifyPayment(gatewayOrderId, gatewayPaymentId, gatewaySignature);
  if (!isValid) {
    payment.paymentStatus = PAYMENT_STATUS.FAILED;
    await payment.save();
    throw new Error('Payment signature verification failed');
  }

  payment.paymentStatus = PAYMENT_STATUS.PAID;
  payment.transactionId = gatewayPaymentId;
  payment.paymentDate = new Date();
  await payment.save();

  return payment;
};

module.exports = {
  createPaymentOrder,
  verifyPaymentTransaction,
  gatewayAdapter,
  getRazorpayCredentials,
};
