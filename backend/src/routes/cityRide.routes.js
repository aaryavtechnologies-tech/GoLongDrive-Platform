// src/routes/cityRide.routes.js

const router = require('express').Router();
const {
  getNearbyDrivers,
  estimateCityRide,
  bookCityRide,
  getCurrentCityRide,
  selectCityDriver,
  selectCashPayment,
} = require('../controllers/cityRide.controller');
const { authenticate } = require('../middleware/auth.middleware');
const { requireRole } = require('../middleware/role.middleware');
const { ROLES } = require('../utils/constants');

const isCustomer = [authenticate, requireRole(ROLES.CUSTOMER)];

router.get('/nearby-drivers', isCustomer, getNearbyDrivers);
router.post('/estimate', isCustomer, estimateCityRide);
router.post('/book', isCustomer, bookCityRide);
router.get('/current', isCustomer, getCurrentCityRide);
router.post('/:id/select-driver', isCustomer, selectCityDriver);
router.post('/:id/pay-cash', isCustomer, selectCashPayment);

module.exports = router;
