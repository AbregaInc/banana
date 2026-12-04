import catalog from "../../Shared/DataCatalog.json" with { type: "json" };

export const CATALOG = new Map(catalog.types.map((t) => [t.type, Object.freeze({ analytics: [], ...t })]));

export const T2_TYPES = [...CATALOG.values()].filter((t) => t.tier === "T2").map((t) => t.type);
