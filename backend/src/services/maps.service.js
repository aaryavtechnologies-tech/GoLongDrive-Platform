// src/services/maps.service.js
// Native fetch implementation (compatible with Node 18+) without external axios dependency

const httpGet = async (url, options = {}) => {
  const params = options.params || {};
  const query = new URLSearchParams(params).toString();
  const fullUrl = query ? `${url}?${query}` : url;
  const res = await fetch(fullUrl);
  const data = await res.json();
  return { data };
};

const getApiKey = () => {
  return process.env.GOOGLE_MAPS_API_KEY || process.env.OLA_MAPS_API_KEY || '';
};

const isConfigured = () => {
  const key = getApiKey();
  return key && key !== 'YOUR_GOOGLE_MAPS_API_KEY' && key !== 'YOUR_OLA_MAPS_API_KEY';
};

const placesRequest = async (url, options) => {
  if (!isConfigured()) throw new Error('Google Maps key is not configured on the server');
  const response = await fetch(url, {
    ...options,
    headers: {
      'X-Goog-Api-Key': getApiKey(),
      ...(options?.headers || {}),
    },
    signal: AbortSignal.timeout(10000),
  });
  const body = await response.json();
  if (!response.ok || body.error) {
    const code = body.error?.status || response.status;
    throw new Error(`Google Places ${code}: ${body.error?.message || 'Request failed'}`);
  }
  return body;
};

const useNewPlaces = () => process.env.GOOGLE_PLACES_API_VERSION === 'new';

const legacyAutocomplete = async (input, origin, sessionToken) => {
  if (!isConfigured()) throw new Error('Google Maps key is not configured on the server');
  const response = await httpGet('https://maps.googleapis.com/maps/api/place/autocomplete/json', {
    params: {
      input, key: getApiKey(), components: 'country:in',
      ...(origin && { location: `${origin.latitude},${origin.longitude}`,
        origin: `${origin.latitude},${origin.longitude}`, radius: 20000 }),
      ...(sessionToken && { sessiontoken: sessionToken }),
    },
  });
  if (response.data.status !== 'OK' && response.data.status !== 'ZERO_RESULTS') {
    throw new Error(`Google Places ${response.data.status}: ${response.data.error_message || 'Request failed'}`);
  }
  return (response.data.predictions || []).map(place => ({
    placeId: place.place_id,
    mainText: place.structured_formatting?.main_text || place.description || '',
    secondaryText: place.structured_formatting?.secondary_text || '',
    distanceMeters: place.distance_meters ?? null,
  }));
};

const autocomplete = async (input, { lat, lng, sessionToken } = {}) => {
  const origin = Number.isFinite(lat) && Number.isFinite(lng) &&
    lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180
    ? { latitude: lat, longitude: lng } : null;
  if (!useNewPlaces()) return legacyAutocomplete(input, origin, sessionToken);
  const body = {
    input,
    includedRegionCodes: ['in'],
    ...(origin && {
      origin,
      locationBias: { circle: { center: origin, radius: 20000 } },
    }),
    ...(sessionToken && { sessionToken }),
  };
  const data = await placesRequest('https://places.googleapis.com/v1/places:autocomplete', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  return (data.suggestions || []).flatMap(item => {
    const place = item.placePrediction;
    if (!place?.placeId) return [];
    return [{
      placeId: place.placeId,
      mainText: place.structuredFormat?.mainText?.text || place.text?.text || '',
      secondaryText: place.structuredFormat?.secondaryText?.text || '',
      distanceMeters: place.distanceMeters ?? null,
    }];
  });
};

const placeDetails = async (placeId, sessionToken) => {
  if (!/^[A-Za-z0-9_-]+$/.test(placeId)) throw new Error('Invalid place ID');
  if (!useNewPlaces()) {
    if (!isConfigured()) throw new Error('Google Maps key is not configured on the server');
    const response = await httpGet('https://maps.googleapis.com/maps/api/place/details/json', {
      params: { place_id: placeId, key: getApiKey(),
        fields: 'formatted_address,geometry,name',
        ...(sessionToken && { sessiontoken: sessionToken }) },
    });
    if (response.data.status !== 'OK') {
      throw new Error(`Google Places ${response.data.status}: ${response.data.error_message || 'Request failed'}`);
    }
    const location = response.data.result?.geometry?.location;
    if (!Number.isFinite(location?.lat) || !Number.isFinite(location?.lng)) {
      throw new Error('Google Places did not return coordinates');
    }
    return { lat: location.lat, lng: location.lng,
      address: response.data.result?.formatted_address || response.data.result?.name || '' };
  }
  const query = sessionToken ? `?sessionToken=${encodeURIComponent(sessionToken)}` : '';
  const data = await placesRequest(`https://places.googleapis.com/v1/places/${placeId}${query}`, {
    headers: { 'X-Goog-FieldMask': 'location,formattedAddress,displayName' },
  });
  if (!Number.isFinite(data.location?.latitude) || !Number.isFinite(data.location?.longitude)) {
    throw new Error('Google Places did not return coordinates');
  }
  return {
    lat: data.location.latitude,
    lng: data.location.longitude,
    address: data.formattedAddress || data.displayName?.text || '',
  };
};

const geocode = async (address) => {
  if (!isConfigured()) return { lat: 23.0225, lng: 72.5714, address };
  try {
    const response = await httpGet(`https://maps.googleapis.com/maps/api/geocode/json`, {
      params: { address, key: getApiKey() }
    });

    if (response.data.status !== 'OK') {
      const msg = response.data.error_message ? `${response.data.status}: ${response.data.error_message}` : response.data.status;
      throw new Error(`Google Maps geocode status: ${msg}`);
    }

    const result = response.data.results?.[0] || {};
    const location = result.geometry?.location || {};
    return {
      lat: location.lat,
      lng: location.lng,
      address: result.formatted_address || address
    };
  } catch (error) {
    console.error('Google Maps geocode failed:', error.message);
    return { lat: 23.0225, lng: 72.5714, address };
  }
};

const reverseGeocode = async (lat, lng) => {
  if (!isConfigured()) throw new Error('Google Maps key is not configured on the server');
    const response = await httpGet(`https://maps.googleapis.com/maps/api/geocode/json`, {
      params: { latlng: `${lat},${lng}`, key: getApiKey() }
    });

    if (response.data.status !== 'OK') {
      const msg = response.data.error_message ? `${response.data.status}: ${response.data.error_message}` : response.data.status;
      throw new Error(`Google Maps reverse geocode status: ${msg}`);
    }

    const result = response.data.results?.[0] || {};
    if (!result.formatted_address) throw new Error('No address at this point');
    return result.formatted_address;
};

const getRoute = async (originLat, originLng, destLat, destLng, options = {}) => {
  if (!isConfigured()) {
    if (options.strict) throw new Error('Google Maps routing is not configured');
    return {
      distanceText: '100 km',
      distanceValueKm: 100,
      durationText: '2 hours',
      durationValueSec: 7200,
      polyline: 'a~|gFnqxpH~_@yf@'
    };
  }
  try {
    const response = await httpGet(`https://maps.googleapis.com/maps/api/directions/json`, {
      params: {
        origin: `${originLat},${originLng}`,
        destination: `${destLat},${destLng}`,
        key: getApiKey()
      }
    });

    if (response.data.status !== 'OK') {
      const msg = response.data.error_message ? `${response.data.status}: ${response.data.error_message}` : response.data.status;
      throw new Error(`Google Maps directions status: ${msg}`);
    }

    const route = response.data.routes?.[0] || {};
    const leg = route.legs?.[0] || {};

    const distanceMeters = leg.distance?.value || 0;
    const durationSeconds = leg.duration?.value || 0;
    const polyline = route.overview_polyline?.points || '';

    const distanceValueKm = Math.round(distanceMeters / 1000);
    const durationHours = Math.floor(durationSeconds / 3600);
    const durationMins = Math.round((durationSeconds % 3600) / 60);

    let durationText = `${durationMins} mins`;
    if (durationHours > 0) {
      durationText = `${durationHours} hours ${durationMins} mins`;
    }

    return {
      distanceText: leg.distance?.text || `${distanceValueKm} km`,
      distanceValueKm,
      distanceMeters,
      durationText: leg.duration?.text || durationText,
      durationValueSec: durationSeconds,
      polyline
    };
  } catch (error) {
    console.error('Google Maps routing failed:', error.message);
    if (options.strict) throw error;
    return {
      distanceText: '100 km',
      distanceValueKm: 100,
      durationText: '2 hours',
      durationValueSec: 7200,
      polyline: 'a~|gFnqxpH~_@yf@'
    };
  }
};

module.exports = {
  autocomplete,
  placeDetails,
  geocode,
  reverseGeocode,
  getRoute
};
