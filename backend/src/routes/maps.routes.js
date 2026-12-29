// src/routes/maps.routes.js
const router = require('express').Router();
const mapsService = require('../services/maps.service');
const { sendSuccess } = require('../helpers/response.helper');
const asyncHandler = require('../utils/asyncHandler');
const ApiError = require('../utils/ApiError');

/**
 * GET /api/v1/maps/autocomplete
 */
router.get('/autocomplete', asyncHandler(async (req, res) => {
  const { input, lat, lng, sessionToken } = req.query;
  if (!input) throw ApiError.badRequest('Input query parameter is required');
  const latitude = lat == null ? undefined : Number(lat);
  const longitude = lng == null ? undefined : Number(lng);
  if ((lat != null || lng != null) && (!Number.isFinite(latitude) || !Number.isFinite(longitude) ||
    latitude < -90 || latitude > 90 || longitude < -180 || longitude > 180)) {
    throw ApiError.badRequest('Valid lat and lng are required');
  }
  if (sessionToken && !/^[a-f0-9-]{16,64}$/i.test(sessionToken)) {
    throw ApiError.badRequest('Invalid session token');
  }
  let suggestions;
  try {
    suggestions = await mapsService.autocomplete(input, { lat: latitude, lng: longitude, sessionToken });
  } catch (error) {
    throw new ApiError(503, `Place search unavailable: ${error.message}`);
  }
  return sendSuccess(res, 200, 'Suggestions retrieved', { suggestions });
}));

/**
 * GET /api/v1/maps/details
 */
router.get('/details', asyncHandler(async (req, res) => {
  const { placeId, sessionToken } = req.query;
  if (!placeId) throw ApiError.badRequest('placeId query parameter is required');
  let details;
  try {
    details = await mapsService.placeDetails(placeId, sessionToken);
  } catch (error) {
    throw new ApiError(503, `Place details unavailable: ${error.message}`);
  }
  return sendSuccess(res, 200, 'Place details retrieved', details);
}));

/**
 * GET /api/v1/maps/geocode
 */
router.get('/geocode', asyncHandler(async (req, res) => {
  const { address } = req.query;
  if (!address) throw ApiError.badRequest('Address query parameter is required');
  const coordinates = await mapsService.geocode(address);
  return sendSuccess(res, 200, 'Coordinates geocoded', coordinates);
}));

/**
 * GET /api/v1/maps/reverse-geocode
 */
router.get('/reverse-geocode', asyncHandler(async (req, res) => {
  const { lat, lng } = req.query;
  if (!lat || !lng || !Number.isFinite(Number(lat)) || !Number.isFinite(Number(lng))) {
    throw ApiError.badRequest('Valid lat and lng query parameters are required');
  }
  let address;
  try {
    address = await mapsService.reverseGeocode(Number(lat), Number(lng));
  } catch (error) {
    throw new ApiError(503, `Address lookup unavailable: ${error.message}`);
  }
  return sendSuccess(res, 200, 'Address reverse geocoded', { address });
}));

/**
 * POST /api/v1/maps/route
 */
router.post('/route/live', asyncHandler(async (req, res) => {
  const { originLat, originLng, destinationLat, destinationLng } = req.body;
  const numbers = [originLat, originLng, destinationLat, destinationLng].map(Number);
  if (numbers.some(value => !Number.isFinite(value)) ||
      Math.abs(numbers[0]) > 90 || Math.abs(numbers[1]) > 180 ||
      Math.abs(numbers[2]) > 90 || Math.abs(numbers[3]) > 180) {
    throw ApiError.badRequest('Valid origin and destination coordinates are required');
  }
  const route = await mapsService.getRoute(...numbers, { strict: true });
  if (!route.polyline) throw new Error('No driving route available');
  return sendSuccess(res, 200, 'Live route computed', route);
}));

router.post('/route', asyncHandler(async (req, res) => {
  const { originLat, originLng, destinationLat, destinationLng } = req.body;
  if (originLat === undefined || originLng === undefined || destinationLat === undefined || destinationLng === undefined) {
    throw ApiError.badRequest('originLat, originLng, destinationLat, and destinationLng are required in request body');
  }
  const route = await mapsService.getRoute(
    parseFloat(originLat),
    parseFloat(originLng),
    parseFloat(destinationLat),
    parseFloat(destinationLng)
  );
  return sendSuccess(res, 200, 'Route computed', route);
}));

/**
 * POST /api/v1/maps/distance
 */
router.post('/distance', asyncHandler(async (req, res) => {
  const { originLat, originLng, destinationLat, destinationLng } = req.body;
  if (originLat === undefined || originLng === undefined || destinationLat === undefined || destinationLng === undefined) {
    throw ApiError.badRequest('originLat, originLng, destinationLat, and destinationLng are required in request body');
  }
  const route = await mapsService.getRoute(
    parseFloat(originLat),
    parseFloat(originLng),
    parseFloat(destinationLat),
    parseFloat(destinationLng)
  );
  return sendSuccess(res, 200, 'Distance computed', {
    distanceText: route.distanceText,
    distanceValueKm: route.distanceValueKm,
    durationText: route.durationText,
    durationValueSec: route.durationValueSec
  });
}));

module.exports = router;
