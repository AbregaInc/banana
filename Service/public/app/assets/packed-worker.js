import { decodePacked } from './packed-decode.js';

self.onmessage = ({ data }) => {
  try {
    self.postMessage({ result: decodePacked(data.buffer, data.marker) });
  } catch (error) {
    self.postMessage({ error: error?.message || 'Could not decode data.' });
  }
};
