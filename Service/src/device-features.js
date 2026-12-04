export const DEVICE_FEATURES = Object.freeze(["mail", "mailAlerts"]);

const NAME = /^[a-z][A-Za-z0-9]{0,31}$/;
const MOST = 16;

export function parseCapabilities(input) {
  if (input === undefined || input === null) return undefined;
  if (!Array.isArray(input) || input.length > MOST) return null;
  if (!input.every((name) => typeof name === "string" && NAME.test(name))) return null;
  return [...new Set(input)].sort();
}

export const capabilitiesColumn = (capabilities) => capabilities === undefined ? null : JSON.stringify(capabilities);

const LEGACY = Object.freeze({
  mail: (device) => typeof device.bundle === "string" && device.bundle.endsWith(".beta"),
});

export function deviceHas(device, feature) {
  if (device.capabilities === null || device.capabilities === undefined) return LEGACY[feature]?.(device) ?? false;
  try {
    const names = JSON.parse(device.capabilities);
    return Array.isArray(names) && names.includes(feature);
  } catch {
    return false;
  }
}
